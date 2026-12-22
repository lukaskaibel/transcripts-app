import Foundation

// Added for Transcripts (not part of upstream FluidAudio).

/// Who speaks in the analysis windows of a recording, with each one's voice, kept so a later diarization of the same
/// audio needn't run the models on them again.
///
/// The windows are analysed one by one; only telling the voices apart (`OfflineDiarizerManager.cluster`) needs the whole
/// recording. So the windows of a recording that is still running can be analysed as soon as their audio is there
/// (`OfflineDiarizerManager.prepareNextWindows`), and diarizing the whole recording gives the same result with them as
/// without. They are analysed in the same batches as in one pass, so even the last digits are the same. Whoever keeps
/// them answers for the audio being the same: see `forget(after:)`.
public struct DiarizedWindows: Sendable {
    /// As many windows as the segmentation model gets at once in a pass over a whole recording.
    static let batch = 32

    struct Voice: Sendable {
        var window: Int
        var speaker: Int
        var startFrame: Int
        var endFrame: Int
        var startTime: Double
        var endTime: Double
        var embedding: [Float]
    }

    /// Per window and frame, who speaks: a bit per speaker.
    private(set) var speaking: [[UInt8]] = []
    private(set) var offsets: [Double] = []
    private(set) var voices: [Voice] = []
    private(set) var frameDuration = 0.0
    private(set) var speakers = 0
    private var layout = (window: 0, step: 0)

    public init() {}

    /// How many windows are known: whole batches of them.
    public var count: Int { speaking.count }

    /// Drops the windows that reach into the audio after `sample`: from there on, the audio is not the same any more.
    public mutating func forget(after sample: Int) {
        guard count > 0, layout.step > 0 else { return }
        let whole = sample < layout.window ? 0 : (sample - layout.window) / layout.step + 1
        let keep = min(count, whole / Self.batch * Self.batch)
        speaking.removeLast(count - keep)
        offsets.removeLast(offsets.count - keep)
        voices.removeAll { $0.window >= keep }
    }

    mutating func add(_ prepared: PreparedDiarization, layout: (window: Int, step: Int)) {
        self.layout = layout
        frameDuration = prepared.segmentation.frameDuration
        speakers = prepared.segmentation.numSpeakers
        offsets += prepared.segmentation.chunkOffsets
        speaking += prepared.segmentation.speakerWeights.map { frames in
            frames.map { weights in
                weights.indices.reduce(UInt8(0)) { weights[$1] > 0 ? $0 | 1 << UInt8($1) : $0 }
            }
        }
        voices += prepared.timedEmbeddings.map {
            Voice(
                window: $0.chunkIndex, speaker: $0.speakerIndex, startFrame: $0.startFrame, endFrame: $0.endFrame,
                startTime: $0.startTime, endTime: $0.endTime, embedding: $0.embedding256)
        }
    }
}

@available(macOS 14.0, iOS 17.0, *)
extension OfflineDiarizerManager {
    /// Analyses the next batch of windows of a recording that is still running, where `audio` is what there is of it so
    /// far. False when there isn't enough audio for another batch yet.
    public func prepareNextWindows(of audio: AudioSampleSource, into windows: inout DiarizedWindows) async throws -> Bool {
        let layout = windowLayout
        let next = windows.count..<windows.count + DiarizedWindows.batch
        guard (next.upperBound - 1) * layout.step + layout.window <= audio.sampleCount else { return false }
        let prepared = try await prepare(audioSource: audio, windows: next)
        guard prepared.segmentation.numChunks == next.count else {
            throw OfflineDiarizationError.processingFailed("Segmentation left out windows")
        }
        windows.add(prepared, layout: layout)
        return true
    }

    /// Diarizes a whole recording with the windows already analysed.
    public func process(
        _ audio: AudioSampleSource, with windows: DiarizedWindows, progressCallback: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> DiarizationResult {
        guard windows.count > 0 else {
            return try await process(audioSource: audio, audioLoadingSeconds: 0, progressCallback: progressCallback)
        }
        let rest = try await prepare(
            audioSource: audio, windows: windows.count..<Int.max / windowLayout.step, progressCallback: progressCallback)
        let voices = windows.voices + rest.timedEmbeddings.map {
            DiarizedWindows.Voice(
                window: $0.chunkIndex, speaker: $0.speakerIndex, startFrame: $0.startFrame, endFrame: $0.endFrame,
                startTime: $0.startTime, endTime: $0.endTime, embedding: $0.embedding256)
        }
        let rho = try await rhoFeatures(of: voices.map(\.embedding))
        let known = windows.speaking.map { frames in
            frames.map { mask in (0..<windows.speakers).map { mask & 1 << UInt8($0) != 0 ? Float(1) : 0 } }
        }
        let segmentation = SegmentationOutput(
            logProbs: [],
            speakerWeights: known + rest.segmentation.speakerWeights,
            numChunks: windows.count + rest.segmentation.numChunks,
            numFrames: rest.segmentation.numFrames,
            numSpeakers: rest.segmentation.numSpeakers,
            chunkOffsets: windows.offsets + rest.segmentation.chunkOffsets,
            frameDuration: rest.segmentation.frameDuration
        )
        return try cluster(
            PreparedDiarization(
                audioSource: audio,
                segmentation: segmentation,
                timedEmbeddings: zip(voices, rho).map { voice, rho in
                    TimedEmbedding(
                        chunkIndex: voice.window, speakerIndex: voice.speaker, startFrame: voice.startFrame,
                        endFrame: voice.endFrame, frameWeights: [], startTime: voice.startTime, endTime: voice.endTime,
                        embedding256: voice.embedding, rho128: rho)
                },
                audioLoadingSeconds: 0,
                segmentationSeconds: rest.segmentationSeconds,
                embeddingExtractionSeconds: rest.embeddingExtractionSeconds,
                prepareWallSeconds: rest.prepareWallSeconds
            ))
    }
}
