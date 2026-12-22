import Accelerate
import Foundation

/// Takes the call's echo out of the microphone while a meeting is recorded, so the live transcript doesn't show what
/// comes out of the speakers a second time, as the user's words.
///
/// The recording itself keeps the microphone as it was; the pass afterwards cleans that on its own (`EchoCleaner`), with
/// all it can look back and ahead on. Here there is only what was heard so far: every few seconds the echo's delay is
/// measured, and the echo learned again from the last minute. It takes some ten seconds of the call talking until the
/// first echo is known; until then, and with headphones, the microphone goes through unchanged.
///
/// Not thread-safe: both tracks are handed to it from one task.
final class LiveEchoCanceller {
    /// A piece of the microphone, with what it takes to judge the words heard in it (see `MicrophoneWords`).
    struct Heard: Sendable {
        /// Without the echo.
        var cleaned: [Float] = []
        var raw: [Float] = []
        /// The call as it arrived in the microphone at that time.
        var call: [Float] = []
    }

    private typealias Bands = EchoSuppressor.Bands
    private static let hop = EchoSuppressor.hop
    private static let frameLength = EchoSuppressor.frameLength
    /// The echo is learned from the last minute, in frames of 16 ms.
    private static let memoryFrames = 3_750
    /// How many of the last delays count (one every 3 s).
    private static let delaysRemembered = 20
    /// How far one track may fall behind the other; what is missing then counts as silence. A call that delivers
    /// nothing (macOS does that while no app plays sound) must not hold up what the user says for longer. The recording
    /// fills such gaps with silence as well, once the track goes on, so both stay at the same time.
    private static let patience = SpeechAudio.samples(1)
    /// The call's power is kept for this many frames (8 s).
    private static let ringSize = 512

    /// Both tracks from sample `base` of the recording on.
    private var microphone: [Float] = []
    private var call: [Float] = []
    private var base = 0
    /// How much of each track was handed over. Less than there is of it where silence stands in for what is late.
    private var microphoneHeard = 0
    private var callHeard = 0
    private var microphoneEnd: Int { base + microphone.count }
    private var callEnd: Int { base + call.count }

    /// The next frame of the microphone to clean, and of the call to look at.
    private var nextFrame = 0
    private var nextCallFrame = 0
    /// The call's power per bin of its last frames.
    private var ring = [Float](repeating: 0, count: ringSize * EchoSuppressor.Bands.bins)
    /// Power per band of the last frames, up to `nextFrame` and `nextCallFrame`.
    private var microphoneBands: [Float] = []
    private var callBands: [Float] = []

    private var measured: [Double?] = []
    private var nextDelayBlock = 0
    /// How many frames later the call arrives in the microphone.
    private var shift = 0

    private let filter = EchoFilter()
    private let fft = RealFFT(count: EchoSuppressor.frameLength)
    private let delayFFT = RealFFT(count: 1 << 16)
    private var power = [Float](repeating: 0, count: EchoSuppressor.Bands.bins)

    /// Whether an echo is being taken out right now.
    var hearsEcho: Bool { filter.model != nil }

    /// Adds what the call played and returns the microphone's samples that are ready with it.
    func hear(call samples: [Float]) -> Heard {
        call += samples.dropFirst(callEnd - callHeard)
        callHeard += samples.count
        return advance(isLast: false)
    }

    /// Adds what the microphone heard and returns the cleaned samples that are ready, following those before.
    func hear(microphone samples: [Float]) -> Heard {
        microphone += samples.dropFirst(microphoneEnd - microphoneHeard)
        microphoneHeard += samples.count
        return advance(isLast: false)
    }

    /// The rest of the microphone, when the recording ends.
    func finish() -> Heard {
        var output = advance(isLast: true)
        // The last half frame got only one window, what follows none: as it was.
        let rest = min(microphone.count, nextFrame * Self.hop - base)..<microphone.count
        output.cleaned += microphone[rest]
        add(rest, to: &output)
        return output
    }

    /// The raw microphone and the call that go with a stretch of the cleaned microphone.
    private func add(_ range: Range<Int>, to output: inout Heard) {
        output.raw += microphone[range]
        let arriving = range.lowerBound - shift * Self.hop..<range.upperBound - shift * Self.hop
        let there = arriving.clamped(to: 0..<call.count)
        output.call += repeatElement(0, count: there.isEmpty ? arriving.count : there.lowerBound - arriving.lowerBound)
        output.call += call[there]
        output.call += repeatElement(0, count: output.raw.count - output.call.count)
    }

    private func advance(isLast: Bool) -> Heard {
        if microphoneEnd - callEnd > Self.patience { call += repeatElement(0, count: microphoneEnd - callEnd - Self.patience) }
        if callEnd - microphoneEnd > Self.patience { microphone += repeatElement(0, count: callEnd - microphoneEnd - Self.patience) }
        while nextCallFrame * Self.hop + Self.frameLength <= callEnd { lookAtCall() }
        var output = Heard()
        while nextFrame * Self.hop + Self.frameLength <= microphoneEnd {
            let callIsThere = nextFrame - shift + 1 < nextCallFrame
            guard callIsThere || isLast else { break }
            clean(into: &output)
        }
        while EchoSuppressor.samplesNeeded(forDelayOf: nextDelayBlock) <= min(microphoneEnd, callEnd) { learn() }
        forget()
        return output
    }

    private func lookAtCall() {
        fft.power(of: call, at: nextCallFrame * Self.hop - base, window: Bands.window, into: &power)
        let slot = nextCallFrame % Self.ringSize
        ring.replaceSubrange(slot * Bands.bins..<(slot + 1) * Bands.bins, with: power)
        Self.append(power, to: &callBands)
        nextCallFrame += 1
    }

    private func clean(into output: inout Heard) {
        let start = nextFrame * Self.hop - base
        fft.power(of: microphone, at: start, window: Bands.window, into: &power)
        Self.append(power, to: &microphoneBands)
        filter.clean(microphone, at: start, frame: nextFrame, into: &output.cleaned) { history, offset in
            arriving(at: nextFrame, into: &history, at: offset)
        }
        add(start..<start + Self.hop, to: &output)
        nextFrame += 1
    }

    /// The call as it arrives in the microphone at `frame`, with a frame of slack either way.
    private func arriving(at frame: Int, into target: inout [Float], at offset: Int) {
        target.replaceSubrange(offset..<offset + Bands.bins, with: repeatElement(0, count: Bands.bins))
        for source in frame - shift - 1...frame - shift + 1 {
            guard source >= max(0, nextCallFrame - Self.ringSize), source < nextCallFrame else { continue }
            let slot = source % Self.ringSize
            ring.withUnsafeBufferPointer { values in
                target.withUnsafeMutableBufferPointer { target in
                    let destination = target.baseAddress! + offset
                    vDSP_vmax(destination, 1, values.baseAddress! + slot * Bands.bins, 1, destination, 1, vDSP_Length(Bands.bins))
                }
            }
        }
    }

    /// Measures the delay once more and learns the echo of the last minute.
    private func learn() {
        measured.append(EchoSuppressor.delay(ofBlock: nextDelayBlock, microphone: microphone, reference: call, base: base, length: min(microphoneEnd, callEnd), fft: delayFFT))
        if measured.count > Self.delaysRemembered { measured.removeFirst() }
        nextDelayBlock += 1
        guard let delay = Self.delay(from: measured) else {
            filter.model = nil
            return
        }
        let shift = Int((delay / Double(Self.hop)).rounded())
        // Once a minute is behind it, the echo hardly changes: learning it every 9 s is enough then.
        guard filter.model == nil || shift != self.shift || nextDelayBlock <= Self.delaysRemembered || nextDelayBlock % 3 == 0 else { return }
        self.shift = shift

        let bands = Bands.count
        let count = min(microphoneBands.count / bands, Self.memoryFrames)
        let firstFrame = nextFrame - count
        let firstCallFrame = nextCallFrame - callBands.count / bands
        var aligned = [Float](repeating: 0, count: count * bands)
        for row in 0..<count {
            let source = firstFrame + row - shift
            guard source - 1 >= firstCallFrame, source + 1 < nextCallFrame else { continue }
            let from = (source - firstCallFrame) * bands
            for band in 0..<bands { aligned[row * bands + band] = max(callBands[from - bands + band], callBands[from + band], callBands[from + bands + band]) }
        }
        let model = EchoSuppressor.EchoModel.fit(microphone: Array(microphoneBands.suffix(count * bands)), aligned: aligned)
        // Too little of the call yet to learn from: what was learned before still holds.
        guard let model else { return }
        filter.model = model.echoShare >= 0.02 ? model : nil
    }

    /// The delay that most of the last few measured agree on; nil when they don't, as without an echo.
    static func delay(from measured: [Double?]) -> Double? {
        let last = measured.compactMap { $0 }.suffix(5)
        guard last.count >= 2 else { return nil }
        let middle = last.sorted()[last.count / 2]
        let agreeing = last.filter { abs($0 - middle) <= Double(frameLength) }
        return agreeing.count >= 2 && agreeing.count * 2 > last.count ? middle : nil
    }

    /// Lets go of what isn't needed any more, a few seconds at a time.
    private func forget() {
        let neededForDelay = nextDelayBlock * EchoSuppressor.delayBlock - SpeechAudio.samples(4)
        let surplus = min(nextFrame * Self.hop, nextCallFrame * Self.hop, neededForDelay) - base
        if surplus > SpeechAudio.samples(4) {
            microphone.removeFirst(surplus)
            call.removeFirst(surplus)
            base += surplus
        }
        // The call's side a little longer, for the delay.
        Self.trim(&microphoneBands, to: Self.memoryFrames)
        Self.trim(&callBands, to: Self.memoryFrames + Self.ringSize)
    }

    private static func trim(_ bands: inout [Float], to frames: Int) {
        let surplus = bands.count - frames * Bands.count
        if surplus > 500 * Bands.count { bands.removeFirst(surplus) }
    }

    private static func append(_ power: [Float], to bands: inout [Float]) {
        let offset = bands.count
        bands += repeatElement(0, count: Bands.count)
        EchoSuppressor.sumBands(power, into: &bands, at: offset)
    }
}

extension EchoSuppressor {
    /// What the live transcript hears of a recorded microphone: the two tracks handed over a tenth of a second at a time.
    public static func cleanLive(microphone: [Float], call: [Float]) -> [Float] {
        let canceller = LiveEchoCanceller()
        let chunk = SpeechAudio.samples(0.1)
        var output: [Float] = []
        output.reserveCapacity(microphone.count)
        for start in stride(from: 0, to: max(microphone.count, call.count), by: chunk) {
            if start < call.count { output += canceller.hear(call: Array(call[start..<min(call.count, start + chunk)])).cleaned }
            if start < microphone.count { output += canceller.hear(microphone: Array(microphone[start..<min(microphone.count, start + chunk)])).cleaned }
        }
        return output + canceller.finish().cleaned
    }
}
