import Accelerate
import Foundation

/// Takes the call's echo out of the microphone track after a meeting.
///
/// Through speakers, the call comes back into the microphone a moment later and quieter: every remote
/// voice ends up in the recording twice, and in the user's own lines. The call track is the clean original,
/// so the echo can be predicted from it: how much of each frequency band of the call reaches the
/// microphone, with which delay, and how long the room lets it ring. Wherever that prediction explains what
/// the microphone heard, the microphone is turned down; where the user speaks over it, it stays.
///
/// With headphones there is no echo, and the microphone is left as it is.
public enum EchoSuppressor {
    static let frameLength = 512
    static let hop = 256
    /// The echo's tail in frames (24 × 16 ms): how long the room keeps a sound going.
    static let taps = 24
    /// Predicted echo is weighed this many times over before it is taken out: the prediction is rough, and a
    /// little echo left over is worse than a little of the user's voice taken away while the call talks.
    static let overestimation: Float = 8
    /// The quietest a frequency is turned down to (-40 dB).
    static let floor: Float = 0.01

    /// The microphone without the call's echo, or nil when there is none worth taking out.
    public static func clean(microphone: [Float], reference: [Float]) -> [Float]? {
        let cleaner = EchoCleaner()
        let cleaned = cleaner.clean(microphone, reference, from: 0, isWhole: true)
        return cleaner.foundEcho ? cleaned : nil
    }

    // MARK: Delay

    /// How much later the call arrives in the microphone, over the meeting. It moves a little (the two
    /// recordings' clocks drift, and repaired old recordings jump), so it is measured every few seconds.
    struct Delays {
        /// Delay in samples per block of `block` samples; positive: the microphone is later.
        var values: [Double]
        var block: Int

        func frameShift(at frame: Int) -> Int {
            let center = Double(frame * EchoSuppressor.hop + EchoSuppressor.frameLength / 2)
            let position = center / Double(block) - 0.5
            let lower = max(0, min(values.count - 1, Int(position.rounded(.down))))
            let upper = min(values.count - 1, lower + 1)
            let fraction = max(0, min(1, position - Double(lower)))
            let delay = values[lower] * (1 - fraction) + values[upper] * fraction
            return Int((delay / Double(EchoSuppressor.hop)).rounded())
        }
    }

    /// The delay is measured on every `delayBlock` samples, on a window of 6 s around them and up to 1 s of lag.
    static let delayBlock = SpeechAudio.samples(3)
    private static let decimation = 4
    private static let delayWindow = SpeechAudio.samples(6) / decimation
    private static let maxLag = SpeechAudio.samples(1) / decimation

    /// The samples needed to measure the delay of `block` as it is measured in a longer recording.
    static func samplesNeeded(forDelayOf block: Int) -> Int {
        max(maxLag + delayWindow + maxLag, (block * delayBlock + delayBlock / 2) / decimation + delayWindow / 2 + maxLag) * decimation
    }

    /// The delay of one block, measured by cross-correlation with phase transform (a sharp peak where the microphone
    /// repeats the call) on a window of the call where someone speaks, at a quarter of the sample rate; nil where there
    /// is no clear peak. `length` is how much there is of both tracks; they are given from sample `base` on.
    static func delay(ofBlock index: Int, microphone: [Float], reference: [Float], base: Int, length: Int, fft: RealFFT) -> Double? {
        let shortLength = length / decimation
        let center = (index * delayBlock + delayBlock / 2) / decimation
        let start = max(maxLag, min(center - delayWindow / 2, shortLength - delayWindow - maxLag))
        guard start >= maxLag, start + delayWindow + maxLag <= shortLength else { return nil }
        let ref = decimated(reference, from: start * decimation - base, by: decimation, count: delayWindow)
        guard SpeechAudio.rms(ref) >= 0.005 else { return nil }
        let mic = decimated(microphone, from: (start - maxLag) * decimation - base, by: decimation, count: delayWindow + 2 * maxLag)
        var a = [Float](repeating: 0, count: fft.count)
        var b = [Float](repeating: 0, count: fft.count)
        a.replaceSubrange(0..<mic.count, with: mic)
        b.replaceSubrange(0..<ref.count, with: ref)
        let lags = Array(fft.phaseCorrelation(a, b)[0..<(2 * maxLag)])
        let (peakIndex, peak) = vDSP.indexOfMaximum(lags)
        let mean = vDSP.meanMagnitude(lags)
        return peak / max(mean, 1e-12) > 12 ? Double((Int(peakIndex) - maxLag) * decimation) : nil
    }

    /// The delay over the meeting from the blocks' `measured` ones: gaps filled from the neighbours, single wrong peaks
    /// smoothed out. Nil where too few blocks have a delay for there to be an echo.
    static func delays(measured: [Double?]) -> Delays? {
        let found = measured.compactMap { $0 }
        guard found.count >= 3, Double(found.count) >= Double(measured.count) * 0.1 else { return nil }
        var filled = measured
        var lastKnown: Double?
        for index in filled.indices {
            if let value = filled[index] { lastKnown = value } else { filled[index] = lastKnown }
        }
        let first = found[0]
        let values = filled.map { $0 ?? first }
        let smoothed = values.indices.map { index -> Double in
            let neighbourhood = values[max(0, index - 2)...min(values.count - 1, index + 2)].sorted()
            return neighbourhood[neighbourhood.count / 2]
        }
        return Delays(values: smoothed, block: delayBlock)
    }

    /// Every `factor`-th sample, averaged over its neighbours (a rough low-pass, enough for finding a delay).
    static func decimated(_ samples: [Float], by factor: Int, count: Int) -> [Float] {
        decimated(samples, from: 0, by: factor, count: count / factor)
    }

    /// `output` samples, starting at `offset`.
    private static func decimated(_ samples: [Float], from offset: Int, by factor: Int, count output: Int) -> [Float] {
        guard output > 0 else { return [] }
        var result = [Float](repeating: 0, count: output)
        let filter = [Float](repeating: 1 / Float(factor), count: factor)
        samples.withUnsafeBufferPointer { input in
            vDSP_desamp(input.baseAddress! + offset, vDSP_Stride(factor), filter, &result, vDSP_Length(output), vDSP_Length(factor))
        }
        return result
    }

    // MARK: Spectra

    /// The window and the frequency bands the suppression works in.
    enum Bands {
        static let bins = frameLength / 2 + 1
        /// First bin of each band, plus the end: narrow bands at the bottom, wide at the top, like hearing.
        static let edges: [Int] = {
            var edges = Set<Int>()
            for step in 0...24 { edges.insert(Int((2 * pow(Double(bins) / 2, Double(step) / 24)).rounded())) }
            return [0] + edges.filter { $0 > 0 && $0 < bins }.sorted() + [bins]
        }()
        static let count = edges.count - 1
        static let ofBin: [Int] = {
            var result = [Int](repeating: 0, count: bins)
            for band in 0..<count {
                for bin in edges[band]..<edges[band + 1] { result[bin] = band }
            }
            return result
        }()

        /// Square root of a periodic Hann window: analysis and synthesis together add up to one.
        static let window: [Float] = (0..<frameLength).map { index in
            Float(sqrt(0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(frameLength))))
        }
    }

    /// Sums a spectrum's power into its bands.
    static func sumBands(_ power: [Float], into target: inout [Float], at offset: Int) {
        power.withUnsafeBufferPointer { bins in
            for band in 0..<Bands.count {
                var sum: Float = 0
                let start = Bands.edges[band]
                vDSP_sve(bins.baseAddress! + start, 1, &sum, vDSP_Length(Bands.edges[band + 1] - start))
                target[offset + band] = sum
            }
        }
    }

    // MARK: Echo model

    /// How much of the call's power reaches the microphone, per band and per frame after the direct sound.
    struct EchoModel {
        /// taps × bands
        var coefficients: [Float]
        /// The echo's share of the microphone's power while the call talks.
        var echoShare: Float

        static let maximumFrames = 20_000

        /// Fits the echo to the power per band (frames × bands) of the microphone and of the call aligned to it.
        static func fit(microphone: [Float], aligned: [Float]) -> EchoModel? {
            let bands = Bands.count
            let frames = aligned.count / bands
            guard frames > taps else { return nil }
            // Frames in which the call clearly talks.
            var loudness = [Float](repeating: 0, count: frames)
            aligned.withUnsafeBufferPointer { values in
                for frame in 0..<frames {
                    vDSP_sve(values.baseAddress! + frame * bands, 1, &loudness[frame], vDSP_Length(bands))
                }
            }
            let threshold = loudness.sorted()[min(frames - 1, Int(Double(frames) * 0.4))]
            var active = (taps..<frames).filter { loudness[$0] > threshold && loudness[$0] > 0 }
            guard active.count >= 200 else { return nil }
            if active.count > maximumFrames {
                let step = Double(active.count) / Double(maximumFrames)
                active = (0..<maximumFrames).map { active[Int(Double($0) * step)] }
            }
            let n = active.count

            var coefficients = [Float](repeating: 0, count: taps * bands)
            var echo: Float = 0
            var total: Float = 0
            var design = [Float](repeating: 0, count: n * taps)
            var target = [Float](repeating: 0, count: n)
            for band in 0..<bands {
                // Scaled so the sums stay in a comfortable range for single precision.
                var scale: Float = 0
                for frame in active { scale += aligned[frame * bands + band] }
                scale = max(scale / Float(n), 1e-20)
                for (row, frame) in active.enumerated() {
                    for tap in 0..<taps { design[row * taps + tap] = aligned[(frame - tap) * bands + band] / scale }
                    target[row] = microphone[frame * bands + band] / scale
                }
                var weights = [Float](repeating: 1, count: n)
                var solution = [Float](repeating: 0, count: taps)
                for _ in 0..<4 {
                    guard let solved = weightedLeastSquares(design, target, weights: weights, rows: n, columns: taps) else { break }
                    solution = solved.map { max($0, 0) }
                    // Frames where the microphone is far louder than the echo would be are the user talking;
                    // they must not teach the model that the echo is loud.
                    let predicted = multiply(design, solution, rows: n, columns: taps)
                    for row in 0..<n { weights[row] = target[row] - predicted[row] > 2 * predicted[row] ? 0.05 : 1 }
                }
                for tap in 0..<taps { coefficients[tap * bands + band] = solution[tap] }
                let predicted = multiply(design, solution, rows: n, columns: taps)
                echo += zip(predicted, target).reduce(0) { $0 + min($1.0, $1.1) } * scale
                total += vDSP.sum(target) * scale
            }
            return EchoModel(coefficients: coefficients, echoShare: total > 0 ? echo / total : 0)
        }

        /// Least squares with a weight per row: (Aᵀ W A) x = Aᵀ W y, solved by Cholesky.
        static func weightedLeastSquares(_ design: [Float], _ target: [Float], weights: [Float], rows: Int, columns: Int) -> [Float]? {
            var weighted = design
            for row in 0..<rows {
                let weight = sqrt(weights[row])
                guard weight != 1 else { continue }
                for column in 0..<columns { weighted[row * columns + column] *= weight }
            }
            let weightedTarget = vDSP.multiply(target, vForce.sqrt(weights))
            var transposed = [Float](repeating: 0, count: rows * columns)
            vDSP_mtrans(weighted, 1, &transposed, 1, vDSP_Length(columns), vDSP_Length(rows))
            var normal = [Float](repeating: 0, count: columns * columns)
            vDSP_mmul(transposed, 1, weighted, 1, &normal, 1, vDSP_Length(columns), vDSP_Length(columns), vDSP_Length(rows))
            var right = [Float](repeating: 0, count: columns)
            vDSP_mmul(transposed, 1, weightedTarget, 1, &right, 1, vDSP_Length(columns), 1, vDSP_Length(rows))
            return solve(normal.map(Double.init), right.map(Double.init), size: columns)?.map(Float.init)
        }

        static func multiply(_ matrix: [Float], _ vector: [Float], rows: Int, columns: Int) -> [Float] {
            var result = [Float](repeating: 0, count: rows)
            vDSP_mmul(matrix, 1, vector, 1, &result, 1, vDSP_Length(rows), 1, vDSP_Length(columns))
            return result
        }

        /// Solves a small symmetric positive system with a touch of regularisation (Cholesky).
        static func solve(_ matrix: [Double], _ vector: [Double], size: Int) -> [Double]? {
            var a = matrix
            let trace = (0..<size).reduce(0.0) { $0 + a[$1 * size + $1] }
            guard trace > 0 else { return nil }
            for i in 0..<size { a[i * size + i] += trace / Double(size) * 1e-4 }
            var lower = [Double](repeating: 0, count: size * size)
            for i in 0..<size {
                for j in 0...i {
                    var sum = a[i * size + j]
                    for k in 0..<j { sum -= lower[i * size + k] * lower[j * size + k] }
                    if i == j {
                        guard sum > 0 else { return nil }
                        lower[i * size + i] = sqrt(sum)
                    } else {
                        lower[i * size + j] = sum / lower[j * size + j]
                    }
                }
            }
            var y = [Double](repeating: 0, count: size)
            for i in 0..<size {
                var sum = vector[i]
                for k in 0..<i { sum -= lower[i * size + k] * y[k] }
                y[i] = sum / lower[i * size + i]
            }
            var x = [Double](repeating: 0, count: size)
            for i in stride(from: size - 1, through: 0, by: -1) {
                var sum = y[i]
                for k in (i + 1)..<size { sum -= lower[k * size + i] * x[k] }
                x[i] = sum / lower[i * size + i]
            }
            return x
        }
    }
}

/// A real-input FFT of a fixed size, on top of vDSP's DFT. Spectra are packed the way vDSP does it:
/// `real[0]` is the DC part, `imaginary[0]` the Nyquist part, and they come out scaled by 2.
final class RealFFT {
    let count: Int
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private var frame: [Float]
    private var evenIn: [Float]
    private var oddIn: [Float]
    private var real: [Float]
    private var imaginary: [Float]

    init(count: Int) {
        self.count = count
        forwardSetup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(count), .FORWARD)!
        inverseSetup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(count), .INVERSE)!
        frame = [Float](repeating: 0, count: count)
        evenIn = [Float](repeating: 0, count: count / 2)
        oddIn = [Float](repeating: 0, count: count / 2)
        real = [Float](repeating: 0, count: count / 2)
        imaginary = [Float](repeating: 0, count: count / 2)
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    /// Spectrum of `count` samples from `start` (zero beyond the end), optionally windowed.
    func forward(_ signal: [Float], at start: Int, window: [Float]? = nil, real: inout [Float], imaginary: inout [Float]) {
        let available = max(0, min(count, signal.count - start))
        if available < count { vDSP.fill(&frame, with: 0) }
        if available > 0 { frame.replaceSubrange(0..<available, with: signal[start..<(start + available)]) }
        if let window { vDSP.multiply(frame, window, result: &frame) }
        frame.withUnsafeBufferPointer { samples in
            samples.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) { pairs in
                evenIn.withUnsafeMutableBufferPointer { even in
                    oddIn.withUnsafeMutableBufferPointer { odd in
                        var split = DSPSplitComplex(realp: even.baseAddress!, imagp: odd.baseAddress!)
                        vDSP_ctoz(pairs, 2, &split, 1, vDSP_Length(count / 2))
                    }
                }
            }
        }
        vDSP_DFT_Execute(forwardSetup, evenIn, oddIn, &real, &imaginary)
    }

    /// Back to `count` samples, undoing the scaling of `forward`.
    func inverse(real: [Float], imaginary: [Float], into output: inout [Float]) {
        vDSP_DFT_Execute(inverseSetup, real, imaginary, &evenIn, &oddIn)
        evenIn.withUnsafeMutableBufferPointer { even in
            oddIn.withUnsafeMutableBufferPointer { odd in
                var split = DSPSplitComplex(realp: even.baseAddress!, imagp: odd.baseAddress!)
                output.withUnsafeMutableBufferPointer { target in
                    target.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) { pairs in
                        vDSP_ztoc(&split, 1, pairs, 2, vDSP_Length(count / 2))
                    }
                }
            }
        }
        vDSP.multiply(1 / Float(2 * count), output, result: &output)
    }

    /// Power per bin (count / 2 + 1 of them) of a packed spectrum, undoing the scaling.
    static func power(real: [Float], imaginary: [Float], into power: inout [Float]) {
        let half = real.count
        power[0] = real[0] * real[0] / 4
        power[half] = imaginary[0] * imaginary[0] / 4
        real.withUnsafeBufferPointer { re in
            imaginary.withUnsafeBufferPointer { im in
                power.withUnsafeMutableBufferPointer { target in
                    var split = DSPSplitComplex(realp: UnsafeMutablePointer(mutating: re.baseAddress! + 1), imagp: UnsafeMutablePointer(mutating: im.baseAddress! + 1))
                    vDSP_zvmags(&split, 1, target.baseAddress! + 1, 1, vDSP_Length(half - 1))
                    var quarter: Float = 0.25
                    vDSP_vsmul(target.baseAddress! + 1, 1, &quarter, target.baseAddress! + 1, 1, vDSP_Length(half - 1))
                }
            }
        }
    }

    func power(of signal: [Float], at start: Int, window: [Float], into power: inout [Float]) {
        forward(signal, at: start, window: window, real: &real, imaginary: &imaginary)
        Self.power(real: real, imaginary: imaginary, into: &power)
    }

    /// Cross-correlation of `a` and `b` (both `count` long, zero-padded) with only the phase kept: a sharp
    /// peak at the lag where `a` repeats `b`. Index k means `a` is k samples later.
    func phaseCorrelation(_ a: [Float], _ b: [Float]) -> [Float] {
        let half = count / 2
        var ar = [Float](repeating: 0, count: half), ai = [Float](repeating: 0, count: half)
        var br = [Float](repeating: 0, count: half), bi = [Float](repeating: 0, count: half)
        forward(a, at: 0, real: &ar, imaginary: &ai)
        forward(b, at: 0, real: &br, imaginary: &bi)
        // DC and Nyquist are real; keep their sign only.
        let dc: Float = ar[0] * br[0] >= 0 ? 1 : -1
        let nyquist: Float = ai[0] * bi[0] >= 0 ? 1 : -1
        var cr = [Float](repeating: 0, count: half), ci = [Float](repeating: 0, count: half)
        var magnitude = [Float](repeating: 0, count: half)
        ar.withUnsafeMutableBufferPointer { arp in
            ai.withUnsafeMutableBufferPointer { aip in
                br.withUnsafeMutableBufferPointer { brp in
                    bi.withUnsafeMutableBufferPointer { bip in
                        cr.withUnsafeMutableBufferPointer { crp in
                            ci.withUnsafeMutableBufferPointer { cip in
                                var first = DSPSplitComplex(realp: arp.baseAddress!, imagp: aip.baseAddress!)
                                var second = DSPSplitComplex(realp: brp.baseAddress!, imagp: bip.baseAddress!)
                                var product = DSPSplitComplex(realp: crp.baseAddress!, imagp: cip.baseAddress!)
                                // conj(b) · a
                                vDSP_zvmul(&second, 1, &first, 1, &product, 1, vDSP_Length(half), -1)
                                vDSP_zvabs(&product, 1, &magnitude, 1, vDSP_Length(half))
                            }
                        }
                    }
                }
            }
        }
        vDSP.add(1e-20, magnitude, result: &magnitude)
        vDSP.divide(cr, magnitude, result: &cr)
        vDSP.divide(ci, magnitude, result: &ci)
        cr[0] = dc
        ci[0] = nyquist
        var result = [Float](repeating: 0, count: count)
        inverse(real: cr, imaginary: ci, into: &result)
        return result
    }
}
