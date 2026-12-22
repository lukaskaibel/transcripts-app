import Foundation

// Added for Transcripts (not part of upstream FluidAudio).

/// How likely each block of a recording is speech, worked out block by block, so it can follow a recording that is still
/// running: the detector hears the blocks one after another and never looks ahead.
public struct SpeechProbabilities: Sendable {
    /// One per block of `VadManager.chunkSize` samples.
    private(set) var values: [Float] = []
    private var state = VadState.initial()
    /// The detector's state now and then, to go on from where the audio turns out to be another.
    private var states: [(blocks: Int, state: VadState)] = []
    private static let blocksPerState = 256

    public init() {}

    /// How many samples the detector heard.
    public var samples: Int { values.count * VadManager.chunkSize }

    /// Drops what comes from the audio after `sample`, and a bit more: up to where the detector can go on from.
    public mutating func forget(after sample: Int) {
        guard sample < samples else { return }
        states.removeAll { $0.blocks * VadManager.chunkSize > sample }
        state = states.last?.state ?? .initial()
        values.removeLast(values.count - (states.last?.blocks ?? 0))
    }

    mutating func add(_ result: VadResult) {
        values.append(result.probability)
        state = result.outputState
        if values.count % Self.blocksPerState == 0 { states.append((values.count, state)) }
    }

    var detectorState: VadState { state }
}

extension VadManager {
    /// Listens to `samples`, which go on where `probabilities` ends. Only whole blocks count; returns how many samples
    /// those were.
    @discardableResult
    public func listen(to samples: ArraySlice<Float>, into probabilities: inout SpeechProbabilities) async throws -> Int {
        var position = samples.startIndex
        while position + Self.chunkSize <= samples.endIndex {
            try Task.checkCancellation()
            probabilities.add(try await processChunk(Array(samples[position..<position + Self.chunkSize]), inputState: probabilities.detectorState))
            position += Self.chunkSize
        }
        return position - samples.startIndex
    }

    /// The stretches of speech in a whole recording, with what is known of its beginning: the same as `segmentSpeech`
    /// on all of it. `probabilities` gets the rest of its whole blocks.
    public func segmentSpeech(
        _ samples: [Float], with probabilities: inout SpeechProbabilities, config: VadSegmentationConfig = .default
    ) async throws -> [VadSegment] {
        if probabilities.samples > samples.count { probabilities.forget(after: samples.count) }
        try await listen(to: samples[probabilities.samples...], into: &probabilities)
        var whole = probabilities
        if whole.samples < samples.count {
            whole.add(try await processChunk(Array(samples[whole.samples...]), inputState: whole.detectorState))
        }
        return await segmentSpeech(probabilities: whole.values, totalSamples: samples.count, config: config)
    }

    /// The stretches of speech in a recording as far as the detector heard it.
    public func segmentSpeech(_ probabilities: SpeechProbabilities, config: VadSegmentationConfig = .default) async -> [VadSegment] {
        await segmentSpeech(probabilities: probabilities.values, totalSamples: probabilities.samples, config: config)
    }
}
