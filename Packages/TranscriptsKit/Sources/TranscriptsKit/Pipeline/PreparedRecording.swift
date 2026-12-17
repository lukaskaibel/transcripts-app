import AVFoundation
import FluidAudio
import Foundation

/// What is known of a recording's final pass before it starts: what the models made of the audio while it was still
/// being recorded (see `RecordingFollower`).
///
/// It is only ever a shortcut. `MeetingProcessor` runs the whole pass over the recording and asks here before it
/// asks a model, so its result is the same with and without. Whatever the models heard is tied to the audio they heard
/// by checksums: where the recording turns out to be another (cut back, a file replaced), it isn't used.
public final class PreparedRecording: @unchecked Sendable {
    // Filled by one task and handed on when that task is done, so never used by two at once.
    var tracks: [Channel: KnownTrack] = [:]
    /// The speech model that wrote down the words.
    private(set) var model: TranscriptionModel?

    /// From now on, the words are `model`'s: those of another one don't count.
    func use(_ model: TranscriptionModel) {
        guard self.model != model else { return }
        self.model = model
        for track in tracks.values { track.words = TranscribedWindows() }
    }
}

/// What the models made of one track. The microphone's is the one without the call's echo, where there was one.
final class KnownTrack: @unchecked Sendable {
    /// Audio is compared in blocks of this many samples (256 ms), the same the speech detector hears.
    static let block = VadManager.chunkSize

    /// One per block heard.
    private(set) var checksums: [Int] = []
    var speech = SpeechProbabilities()
    var words = TranscribedWindows()
    var turns = DiarizedWindows()
    /// The voice in stretches of the track; nil inside: too little to tell.
    private var voices: [[Range<Int>]: [Float]?] = [:]

    /// How many samples were heard.
    var heard: Int { checksums.count * Self.block }

    /// Takes down which audio was heard: whole blocks that follow the ones before.
    func add(_ samples: [Float]) {
        samples.withUnsafeBytes { bytes in
            let size = Self.block * MemoryLayout<Float>.stride
            for start in stride(from: 0, to: bytes.count - size + 1, by: size) {
                checksums.append(Self.checksum(UnsafeRawBufferPointer(rebasing: bytes[start..<start + size])))
            }
        }
    }

    private static func checksum(_ bytes: UnsafeRawBufferPointer) -> Int {
        var hasher = Hasher()
        hasher.combine(bytes: bytes)
        return hasher.finalize()
    }

    /// Keeps only what comes from the audio that `samples` begins with. Returns how many samples are the same.
    @discardableResult
    func keep(for samples: [Float]) -> Int {
        let size = Self.block * MemoryLayout<Float>.stride
        let same = samples.withUnsafeBytes { bytes in
            let blocks = min(checksums.count, bytes.count / size)
            return (0..<blocks).first { checksums[$0] != Self.checksum(UnsafeRawBufferPointer(rebasing: bytes[$0 * size..<($0 + 1) * size])) } ?? blocks
        }
        let end = same * Self.block
        checksums.removeLast(checksums.count - same)
        speech.forget(after: end)
        words.forget(after: end)
        turns.forget(after: end)
        voices = voices.filter { ($0.key.last?.upperBound ?? 0) <= end }
        return end
    }

    func voice(in ranges: [Range<Int>]) -> [Float]?? { voices[ranges] }
    func keep(_ voice: [Float]?, in ranges: [Range<Int>]) { voices[ranges] = .some(voice) }
    var voiceCount: Int { voices.count }
}

extension AudioSampleSource {
    /// The samples in `range`, as far as there are any.
    func samples(in range: Range<Int>) throws -> [Float] {
        let range = range.clamped(to: 0..<sampleCount)
        guard !range.isEmpty else { return [] }
        var result = [Float](repeating: 0, count: range.count)
        try result.withUnsafeMutableBufferPointer { try copySamples(into: $0.baseAddress!, offset: range.lowerBound, count: range.count) }
        return result
    }
}

/// A 16 kHz mono file read where it is needed, without holding it in memory: the file of a recording that is still
/// running, as long as it was when it was opened.
final class RecordedAudio: AudioSampleSource, @unchecked Sendable {
    let sampleCount: Int
    private let file: AVAudioFile
    private let lock = NSLock()

    /// `limit`: no more than this many samples of it.
    init(url: URL, limit: Int = .max) throws {
        file = try AVAudioFile(forReading: url)
        guard file.processingFormat == SpeechAudio.format else { throw AudioError.unsupportedFormat(file.processingFormat.description) }
        sampleCount = min(Int(file.length), limit)
    }

    func copySamples(into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int) throws {
        let range = (max(0, offset)..<max(0, offset) + max(0, count)).clamped(to: 0..<sampleCount)
        guard !range.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(min(range.count, 1 << 20))) else { return }
        try lock.withLock {
            file.framePosition = AVAudioFramePosition(range.lowerBound)
            var done = 0
            while done < range.count {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(range.count - done, 1 << 20)))
                guard buffer.frameLength > 0, let data = buffer.floatChannelData else { throw SpeechError.noAudio }
                (destination + done).update(from: data[0], count: Int(buffer.frameLength))
                done += Int(buffer.frameLength)
            }
        }
    }
}
