import Accelerate
import Foundation

/// Turns the microphone down, frame by frame, where the call's echo explains what it heard (see `EchoSuppressor`).
/// The frames come in order; each gives `hop` samples.
final class EchoFilter {
    private typealias Bands = EchoSuppressor.Bands
    private static let hop = EchoSuppressor.hop
    private static let frameLength = EchoSuppressor.frameLength
    private static let taps = EchoSuppressor.taps
    private static let bins = EchoSuppressor.Bands.bins

    // What carries over from frame to frame.
    /// The aligned call of the last `taps` frames, newest at `frame % taps`.
    private var history = [Float](repeating: 0, count: taps * bins)
    private var previousGain = [Float](repeating: 1, count: bins)
    /// The last frame's second half, still missing the next frame's first.
    private var overlap = [Float](repeating: 0, count: hop)
    private var lastFrameWasCleaned = false

    /// Coefficients per tap and bin; empty without an echo to take out.
    private var perBin: [Float] = []

    private let fft = RealFFT(count: frameLength)
    private var real = [Float](repeating: 0, count: frameLength / 2)
    private var imaginary = [Float](repeating: 0, count: frameLength / 2)
    private var micPower = [Float](repeating: 0, count: bins)
    private var echo = [Float](repeating: 0, count: bins)
    private var gain = [Float](repeating: 0, count: bins)
    private var smoothed = [Float](repeating: 0, count: bins)
    private var frameOut = [Float](repeating: 0, count: frameLength)
    private var block = [Float](repeating: 0, count: hop)

    /// The echo to take out from the next frame on; nil leaves the microphone as it is.
    var model: EchoSuppressor.EchoModel? {
        didSet {
            perBin = [Float](repeating: 0, count: model == nil ? 0 : Self.taps * Self.bins)
            guard let model else { return }
            for tap in 0..<Self.taps {
                for bin in 0..<Self.bins { perBin[tap * Self.bins + bin] = model.coefficients[tap * Bands.count + Bands.ofBin[bin]] }
            }
        }
    }

    /// Cleans the frame that starts at `start` in `microphone`. `arriving` writes the call's power per bin, as it
    /// arrives in the microphone at this frame, into the array it gets, from the given offset on.
    func clean(_ microphone: [Float], at start: Int, frame: Int, into output: inout [Float], arriving: (inout [Float], Int) -> Void) {
        let bins = Self.bins
        let half = Self.frameLength / 2
        let n = vDSP_Length(bins)
        arriving(&history, (frame % Self.taps) * bins)
        guard model != nil else {
            // Nothing to take out: the microphone as it is, but for the end of a frame that was cleaned.
            if lastFrameWasCleaned {
                for index in 0..<Self.hop { block[index] = overlap[index] + microphone[start + index] * Bands.window[index] * Bands.window[index] }
                output += block
            } else {
                output += microphone[start..<start + Self.hop]
            }
            lastFrameWasCleaned = false
            previousGain = [Float](repeating: 1, count: bins)
            return
        }

        // Predicted echo: the call of the last frames through the room.
        vDSP.fill(&echo, with: 0)
        perBin.withUnsafeBufferPointer { coefficients in
            history.withUnsafeBufferPointer { past in
                echo.withUnsafeMutableBufferPointer { sum in
                    for age in 0..<min(Self.taps, frame + 1) {
                        let row = coefficients.baseAddress! + age * bins
                        let pastFrame = past.baseAddress! + ((frame - age) % Self.taps) * bins
                        vDSP_vma(row, 1, pastFrame, 1, sum.baseAddress!, 1, sum.baseAddress!, 1, n)
                    }
                }
            }
        }

        fft.forward(microphone, at: start, window: Bands.window, real: &real, imaginary: &imaginary)
        RealFFT.power(real: real, imaginary: imaginary, into: &micPower)
        // gain = max(floor, 1 - overestimation · echo / microphone), then down at once and back up
        // gently: min(gain, 0.6 · previous + 0.4 · gain).
        var one: Float = 1
        var minusOverestimation = -EchoSuppressor.overestimation
        var lowest = EchoSuppressor.floor
        var keep: Float = 0.6
        var take: Float = 0.4
        vDSP.add(1e-12, micPower, result: &micPower)
        vDSP.divide(echo, micPower, result: &gain)
        gain.withUnsafeMutableBufferPointer { g in
            smoothed.withUnsafeMutableBufferPointer { s in
                vDSP_vsmsa(g.baseAddress!, 1, &minusOverestimation, &one, g.baseAddress!, 1, n)
                vDSP_vthr(g.baseAddress!, 1, &lowest, g.baseAddress!, 1, n)
                vDSP_vsmul(previousGain, 1, &keep, s.baseAddress!, 1, n)
                vDSP_vsma(g.baseAddress!, 1, &take, s.baseAddress!, 1, s.baseAddress!, 1, n)
                vDSP_vmin(g.baseAddress!, 1, s.baseAddress!, 1, g.baseAddress!, 1, n)
            }
        }
        previousGain = gain
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                gain.withUnsafeBufferPointer { g in
                    re[0] *= g[0]
                    im[0] *= g[bins - 1]
                    vDSP_vmul(re.baseAddress! + 1, 1, g.baseAddress! + 1, 1, re.baseAddress! + 1, 1, vDSP_Length(half - 1))
                    vDSP_vmul(im.baseAddress! + 1, 1, g.baseAddress! + 1, 1, im.baseAddress! + 1, 1, vDSP_Length(half - 1))
                }
            }
        }
        fft.inverse(real: real, imaginary: imaginary, into: &frameOut)
        vDSP.multiply(frameOut, Bands.window, result: &frameOut)
        if frame == 0 {
            // The first half frame gets only one window: as it was.
            output += microphone[start..<start + Self.hop]
        } else {
            if !lastFrameWasCleaned {
                for index in 0..<Self.hop {
                    let window = Bands.window[Self.hop + index]
                    overlap[index] = microphone[start + index] * window * window
                }
            }
            vDSP.add(frameOut[0..<Self.hop], overlap, result: &block)
            output += block
        }
        overlap.replaceSubrange(0..<Self.hop, with: frameOut[Self.hop...])
        lastFrameWasCleaned = true
    }
}
