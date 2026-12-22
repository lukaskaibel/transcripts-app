import Foundation

// Added for Transcripts (not part of upstream FluidAudio).

/// What the speech model made of the windows of a recording, kept so a later transcription of the same audio needn't
/// run the model on them again.
///
/// Every window of a long recording is decoded on its own (see `ChunkProcessor`), and where the windows lie depends only
/// on the audio up to a few seconds after each. So the windows of a recording that is still running can be decoded as
/// soon as their audio is there (`AsrManager.transcribeNextWindow`), and the transcription of the whole recording
/// gives the same result with them as without. Whoever keeps the windows answers for the audio being the same: see
/// `forget(after:)`. Windows belong to the model that decoded them.
public final class TranscribedWindows: @unchecked Sendable {
    struct Key: Hashable {
        /// The audio the model heard, in samples.
        var start: Int
        var length: Int
        /// Where the decoder started to count its frames.
        var firstFrame: Int
        var context: Int
        var emitAfter: Int?
    }

    private let lock = NSLock()
    private var tokens: [Key: [ChunkProcessor.TokenWindow]] = [:]
    /// Where the windows to decode ahead start, as far as that is decided, and how many of them are done.
    private var starts = [0]
    private var done = 0

    public init() {}

    /// How many windows are known.
    public var count: Int { lock.withLock { tokens.count } }

    /// Drops what the model made of the audio after `sample`: from there on, the audio turned out to be another. For
    /// transcribing that audio, not for decoding further windows ahead.
    public func forget(after sample: Int) {
        lock.withLock { tokens = tokens.filter { $0.key.start + $0.key.length <= sample } }
    }

    func tokens(for key: Key) -> [ChunkProcessor.TokenWindow]? {
        lock.withLock { tokens[key] }
    }

    func keep(_ window: [ChunkProcessor.TokenWindow], for key: Key) {
        lock.withLock { tokens[key] = window }
    }

    /// The next window to decode ahead: its number, where it starts once that is decided, and where the one before does.
    var next: (index: Int, start: Int?, previousStart: Int) {
        lock.withLock { (done, done < starts.count ? starts[done] : nil, done > 0 ? starts[done - 1] : 0) }
    }

    func plan(start: Int) {
        lock.withLock { starts.append(start) }
    }

    func finishNext() {
        lock.withLock { done += 1 }
    }
}

extension AsrManager {
    /// A second manager on the same loaded models, for work beside this one's.
    public func makeWorker() -> AsrManager? {
        makeWorkerClone()
    }

    /// Transcribes audio of any length, with the windows already decoded, and keeps those it decodes now.
    public func transcribe(
        _ audio: AudioSampleSource, with windows: TranscribedWindows, language: Language? = nil
    ) async throws -> ASRResult {
        guard isAvailable else { throw ASRError.notInitialized }
        if audio.sampleCount <= ASRConstants.maxModelSamples {
            var samples = [Float](repeating: 0, count: audio.sampleCount)
            try samples.withUnsafeMutableBufferPointer {
                guard let base = $0.baseAddress else { return }
                try audio.copySamples(into: base, offset: 0, count: $0.count)
            }
            var state = TdtDecoderState.make(decoderLayers: decoderLayerCount)
            return try await transcribeWithState(samples, decoderState: &state, language: language)
        }
        return try await ChunkProcessor(sampleSource: audio, windows: windows)
            .process(using: self, startTime: Date(), language: language)
    }

    /// Decodes the next window of a recording that is still running, where `audio` is what there is of it so far.
    /// False when there isn't enough audio for another window yet.
    public func transcribeNextWindow(
        of audio: AudioSampleSource, into windows: TranscribedWindows, language: Language? = nil
    ) async throws -> Bool {
        guard isAvailable else { throw ASRError.notInitialized }
        return try await ChunkProcessor(sampleSource: audio, windows: windows).processNextWindow(using: self, language: language)
    }
}
