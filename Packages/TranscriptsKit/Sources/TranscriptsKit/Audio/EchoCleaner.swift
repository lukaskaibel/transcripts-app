import Accelerate
import Foundation

/// Takes the call's echo out of the microphone (see `EchoSuppressor`), a section of the meeting at a time, so it can
/// follow a recording that is still running.
///
/// Each section is cleaned with what the recording up to its end says about the echo. A section counts as whole once
/// there is enough after it to measure the delay at its end; the last one takes the rest. Where the sections are
/// depends on nothing but the audio, so a recording cleaned while it runs comes out exactly like one cleaned
/// afterwards. A meeting shorter than a section is cleaned in one go.
final class EchoCleaner {
    /// A section, in frames of 16 ms: 5 minutes.
    static let sectionFrames = 18_750
    /// The echo is judged on at most this many frames back: 20 minutes.
    static let memoryFrames = 75_000

    private typealias Bands = EchoSuppressor.Bands
    private static let hop = EchoSuppressor.hop
    private static let frameLength = EchoSuppressor.frameLength

    /// Whether any section had an echo worth taking out.
    private(set) var foundEcho = false
    /// How many samples came out so far: sections done.
    private(set) var cleaned = 0

    private var section = 0
    private var measured: [Double?] = []
    /// Power per band of the last `memoryFrames` frames: the microphone, and the call as it arrives there.
    private var microphoneBands: [Float] = []
    private var alignedBands: [Float] = []

    private let filter = EchoFilter()
    private let fft = RealFFT(count: EchoSuppressor.frameLength)
    private let delayFFT = RealFFT(count: 1 << 16)

    /// The samples of both tracks before this one aren't needed any more.
    var neededFrom: Int {
        max(0, min(cleaned - SpeechAudio.samples(2), measured.count * EchoSuppressor.delayBlock - SpeechAudio.samples(4)))
    }

    /// How much of both tracks the next section needs to be a whole one.
    var samplesForNextSection: Int {
        EchoSuppressor.samplesNeeded(forDelayOf: Self.delayBlocks(forSection: section) - 1)
    }

    /// The blocks whose delays a section uses: those up to its end and, for smoothing, a few after.
    private static func delayBlocks(forSection section: Int) -> Int {
        (section + 1) * sectionFrames * hop / EchoSuppressor.delayBlock + 5
    }

    /// Cleans what there is to clean of both tracks, given from sample `base` (at most `neededFrom`) on, and returns
    /// the cleaned microphone from sample `cleaned` on. `isWhole`: nothing comes after it, so everything is cleaned.
    func clean(_ microphone: [Float], _ reference: [Float], from base: Int, isWhole: Bool) -> [Float] {
        let length = base + min(microphone.count, reference.count)
        var output: [Float] = []
        while samplesForNextSection <= length {
            clean(microphone, reference, base: base, length: length, blocks: Self.delayBlocks(forSection: section),
                  frames: section * Self.sectionFrames..<(section + 1) * Self.sectionFrames, into: &output)
            section += 1
        }
        guard isWhole else { return output }
        let frames = length >= SpeechAudio.samples(10) ? 1 + (length - Self.frameLength) / Self.hop : 0
        if frames > section * Self.sectionFrames {
            clean(microphone, reference, base: base, length: length, blocks: (length + EchoSuppressor.delayBlock - 1) / EchoSuppressor.delayBlock,
                  frames: section * Self.sectionFrames..<frames, into: &output)
        }
        // The last half frame got only one window, what follows none: as it was.
        output += microphone[(cleaned - base)...]
        cleaned = base + microphone.count
        return output
    }

    private func clean(_ microphone: [Float], _ reference: [Float], base: Int, length: Int, blocks: Int, frames: Range<Int>, into output: inout [Float]) {
        while measured.count < blocks {
            measured.append(EchoSuppressor.delay(ofBlock: measured.count, microphone: microphone, reference: reference, base: base, length: length, fft: delayFFT))
        }
        let bands = Bands.count
        let delays = EchoSuppressor.delays(measured: measured)
        let shifts = frames.map { delays?.frameShift(at: $0) ?? 0 }
        let lastFrame = (length - Self.frameLength) / Self.hop

        // The call's power per frame, computed when first needed and kept for a while.
        let ringSize = 256
        var ring = [Float](repeating: 0, count: ringSize * Bands.bins)
        var ringBands = [Float](repeating: 0, count: ringSize * bands)
        var ringFrame = [Int](repeating: -1, count: ringSize)
        var power = [Float](repeating: 0, count: Bands.bins)
        /// Where the frame's power is in the ring.
        func referencePower(_ frame: Int) -> Int? {
            guard frame >= 0, frame <= lastFrame else { return nil }
            let slot = frame % ringSize
            if ringFrame[slot] != frame {
                fft.power(of: reference, at: frame * Self.hop - base, window: Bands.window, into: &power)
                ring.replaceSubrange(slot * Bands.bins..<(slot + 1) * Bands.bins, with: power)
                EchoSuppressor.sumBands(power, into: &ringBands, at: slot * bands)
                ringFrame[slot] = frame
            }
            return slot
        }
        /// The call as it arrives in the microphone at `frame`, with a frame of slack either way.
        func arriving(at frame: Int, into target: inout [Float], at offset: Int) {
            let source = frame - shifts[frame - frames.lowerBound]
            let n = vDSP_Length(Bands.bins)
            guard let a = referencePower(source - 1), let b = referencePower(source), let c = referencePower(source + 1) else {
                target.replaceSubrange(offset..<offset + Bands.bins, with: repeatElement(0, count: Bands.bins))
                return
            }
            ring.withUnsafeBufferPointer { values in
                target.withUnsafeMutableBufferPointer { target in
                    let destination = target.baseAddress! + offset
                    vDSP_vmax(values.baseAddress! + a * Bands.bins, 1, values.baseAddress! + b * Bands.bins, 1, destination, 1, n)
                    vDSP_vmax(destination, 1, values.baseAddress! + c * Bands.bins, 1, destination, 1, n)
                }
            }
        }

        // First what the section adds to what is known about the echo. Where no delay is known, nothing: the call's
        // power stays zero, and the fit leaves such frames out.
        var micBands = [Float](repeating: 0, count: frames.count * bands)
        var refBands = micBands
        for frame in frames {
            let row = (frame - frames.lowerBound) * bands
            fft.power(of: microphone, at: frame * Self.hop - base, window: Bands.window, into: &power)
            EchoSuppressor.sumBands(power, into: &micBands, at: row)
            let source = frame - shifts[frame - frames.lowerBound]
            guard delays != nil, let a = referencePower(source - 1), let b = referencePower(source), let c = referencePower(source + 1) else { continue }
            for band in 0..<bands { refBands[row + band] = max(ringBands[a * bands + band], ringBands[b * bands + band], ringBands[c * bands + band]) }
        }
        microphoneBands += micBands
        alignedBands += refBands
        let surplus = microphoneBands.count - Self.memoryFrames * bands
        if surplus > 0 {
            microphoneBands.removeFirst(surplus)
            alignedBands.removeFirst(surplus)
        }
        let model = delays == nil ? nil : EchoSuppressor.EchoModel.fit(microphone: microphoneBands, aligned: alignedBands).flatMap { $0.echoShare >= 0.02 ? $0 : nil }
        if model != nil { foundEcho = true }

        // Then the echo comes out.
        filter.model = model
        output.reserveCapacity(output.count + frames.count * Self.hop)
        for frame in frames {
            filter.clean(microphone, at: frame * Self.hop - base, frame: frame, into: &output) { history, offset in
                arriving(at: frame, into: &history, at: offset)
            }
        }
        cleaned = frames.upperBound * Self.hop
    }
}
