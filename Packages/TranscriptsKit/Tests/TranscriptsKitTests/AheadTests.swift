import Foundation
import Testing
@testable import FluidAudio
@testable import TranscriptsKit

/// What is worked out while a meeting is still recorded (`RecordingFollower`, `PreparedRecording`) and when it must not
/// be used. That the pass gives the same with it as without needs the speech models: `transcripts-cli ahead` checks it.
@Suite struct PreparedRecordingTests {
    static let block = KnownTrack.block

    /// Noise, so no two blocks are the same.
    static func noise(_ blocks: Int, seed: UInt64 = 1) -> [Float] {
        var generator = SeededGenerator(seed: seed)
        return (0..<blocks * block).map { _ in Float.random(in: -0.5...0.5, using: &generator) }
    }

    /// A track heard up to the end of `samples`, with a voice and a window of words in every tenth block.
    static func known(_ samples: [Float]) -> KnownTrack {
        let track = KnownTrack()
        track.add(samples)
        for start in stride(from: 0, to: track.heard, by: 10 * block) {
            track.keep([Float(start)], in: [start..<start + block, start + 2 * block..<start + 10 * block])
            track.words.keep([], for: .init(start: start, length: 10 * block, firstFrame: 0, context: 0, emitAfter: nil))
        }
        return track
    }

    static func voices(_ track: KnownTrack, _ blocks: Int) -> Int {
        stride(from: 0, to: blocks * block, by: 10 * block).filter { track.voice(in: [$0..<$0 + block, $0 + 2 * block..<$0 + 10 * block]) != nil }.count
    }

    @Test func everythingCountsWhereTheRecordingWentOn() {
        let audio = Self.noise(100)
        let track = Self.known(Array(audio[..<(60 * Self.block)]))
        #expect(track.keep(for: audio) == 60 * Self.block)
        #expect(Self.voices(track, 100) == 6)
        #expect(track.words.count == 6)
    }

    @Test func aRecordingCutBackKeepsWhatComesBeforeTheCut() {
        let audio = Self.noise(100)
        let track = Self.known(audio)
        // In the middle of a block, in the middle of a window.
        #expect(track.keep(for: Array(audio[..<(34 * Self.block + 100)])) == 34 * Self.block)
        #expect(Self.voices(track, 100) == 3)
        #expect(track.words.count == 3)
        #expect(track.heard == 34 * Self.block)
    }

    @Test func nothingCountsFromWhereTheAudioIsAnother() {
        var audio = Self.noise(100)
        let track = Self.known(audio)
        audio[55 * Self.block + 7] += 1e-4
        #expect(track.keep(for: audio) == 55 * Self.block)
        #expect(Self.voices(track, 100) == 5)
        #expect(track.words.count == 5)
    }

    @Test func nothingCountsForAnotherRecording() {
        let track = Self.known(Self.noise(50))
        #expect(track.keep(for: Self.noise(50, seed: 2)) == 0)
        #expect(Self.voices(track, 50) == 0)
        #expect(track.words.count == 0)
        // Nor where the file is gone or empty.
        #expect(Self.known(Self.noise(50)).keep(for: []) == 0)
    }

    @Test func wordsOfAnotherModelDontCount() {
        let prepared = PreparedRecording()
        prepared.use(.ultra)
        prepared.tracks[.microphone] = Self.known(Self.noise(50))
        prepared.use(.ultra)
        #expect(prepared.tracks[.microphone]?.words.count == 5)
        prepared.use(.v3)
        #expect(prepared.tracks[.microphone]?.words.count == 0)
        // The voices come from other models, which are always the same.
        #expect(Self.voices(prepared.tracks[.microphone]!, 50) == 5)
    }

    /// The detector goes on from a state it kept, so after a cut it has heard no more than the audio that is left.
    @Test func theSpeechDetectorGoesBackToBeforeTheCut() {
        var speech = SpeechProbabilities()
        for index in 0..<600 { speech.add(VadResult(probability: Float(index), isVoiceActive: false, processingTime: 0, outputState: .initial())) }
        speech.forget(after: 700 * Self.block)
        #expect(speech.values.count == 600)
        speech.forget(after: 590 * Self.block)
        #expect(speech.values.count == 512)
        speech.forget(after: 100 * Self.block)
        #expect(speech.values.isEmpty)
    }

    @Test func aGrowingRecordingIsReadAsItWillBeInTheEnd() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("growing-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = Self.noise(20)
        let writer = try AudioFileWriter(url: url)
        try writer.write(Array(audio[..<(8 * Self.block)]))
        let early = try RecordedAudio(url: url)
        #expect(early.sampleCount == 8 * Self.block)
        let first = try early.samples(in: 3 * Self.block..<8 * Self.block)
        try writer.write(Array(audio[(8 * Self.block)...]))
        // As long as it was when it was opened.
        #expect(try early.samples(in: 7 * Self.block..<20 * Self.block).count == Self.block)
        #expect(try RecordedAudio(url: url).sampleCount == 20 * Self.block)
        #expect(try RecordedAudio(url: url, limit: 5).samples(in: 0..<100).count == 5)
        writer.close()
        let whole = try SpeechAudio.load(url)
        #expect(whole.count == 20 * Self.block)
        #expect(Array(whole[(3 * Self.block)..<(8 * Self.block)]) == first)
    }
}

/// The echo taken out of a recording while it runs, a section at a time.
@Suite struct EchoSectionTests {
    /// A call of noise bursts and what a microphone hears of it, 11 minutes: the echo gets louder halfway.
    static let tracks: (microphone: [Float], call: [Float]) = {
        var generator = SeededGenerator(seed: 5)
        let count = SpeechAudio.samples(660)
        var call = [Float](repeating: 0, count: count)
        var microphone = call
        for index in 0..<count {
            microphone[index] = Float.random(in: -1e-3...1e-3, using: &generator)
            if index / 8_000 % 3 != 0 { call[index] = Float.random(in: -0.3...0.3, using: &generator) }
        }
        let delay = SpeechAudio.samples(0.04)
        for index in delay..<count { microphone[index] += call[index - delay] * (index < count / 2 ? 0.2 : 0.4) }
        return (microphone, call)
    }()

    @Test func aRecordingCleanedWhileItRunsComesOutLikeOneCleanedAfterwards() throws {
        let (microphone, call) = Self.tracks
        let whole = try #require(EchoSuppressor.clean(microphone: microphone, reference: call))
        #expect(whole.count == microphone.count)
        #expect(SpeechAudio.rms(whole) < 0.3 * SpeechAudio.rms(microphone))

        let cleaner = EchoCleaner()
        var pieces: [Float] = []
        while cleaner.samplesForNextSection <= microphone.count {
            // No more of the tracks than is needed, as `RecordingFollower` does it.
            let range = cleaner.neededFrom..<cleaner.samplesForNextSection
            pieces += cleaner.clean(Array(microphone[range]), Array(call[range]), from: range.lowerBound, isWhole: false)
            #expect(pieces.count == cleaner.cleaned)
        }
        #expect(pieces.count == 2 * EchoCleaner.sectionFrames * EchoSuppressor.hop)
        #expect(cleaner.foundEcho)
        #expect(pieces == Array(whole[..<pieces.count]))
    }
}

extension AudioArchiverTests {
    /// The speech models aren't there (still downloading, say): nothing is worked out ahead, nothing waits for it, and
    /// the pass does it all.
    @MainActor @Test func withoutTheModelsNothingIsPrepared() async throws {
        try await withFolder { root in
            let database = try AppDatabase.inMemory()
            let meeting = Meeting(title: "Ohne Modelle", status: .recording, origin: .recording)
            try database.save(meeting)
            let microphone = try source(root, seconds: 4), system = try source(root, seconds: 4)
            let session = RecordingSession(meeting: meeting, database: database, engine: SpeechEngine(), configuration: .init(),
                                           sources: [.microphone: microphone, .system: system])
            try await played([microphone, system], by: session)
            session.pause()
            session.resume()
            await session.stop(cuttingAt: 2)
            let prepared = try #require(await session.follower?.finish())
            #expect(prepared.model == nil)
            #expect(prepared.tracks.values.allSatisfy { $0.heard == 0 && $0.words.count == 0 })
        }
    }

    @Test func whatACrashLeftBehindIsDeletedLater() async throws {
        try await withFolder { root in
            let left = root.appendingPathComponent(RecordingFollower.filePrefix + "1.caf"), other = root.appendingPathComponent("other.caf")
            for file in [left, other] { try Data([1]).write(to: file) }
            RecordingFollower.removeLeftovers(in: root)
            #expect(FileManager.default.fileExists(atPath: left.path))
            RecordingFollower.removeLeftovers(in: root, now: Date().addingTimeInterval(4000))
            #expect(!FileManager.default.fileExists(atPath: left.path))
            #expect(FileManager.default.fileExists(atPath: other.path))
        }
    }

    /// Recorded further before its pass: what was worked out for the part before goes; the new recording has its own.
    @MainActor @Test func resumingDropsWhatWasPrepared() async throws {
        try await withFolder { _ in
            let database = try AppDatabase.inMemory()
            let model = AppModel(database: database, settings: AppSettings(defaults: UserDefaults(suiteName: "TranscriptsTests-\(UUID().uuidString)")!), secrets: MemorySecretStore(), isDemo: true)
            model.followers["weekly"] = RecordingFollower(meetingId: "weekly", channels: [.microphone], database: database, engine: SpeechEngine(), thresholds: .standard)
            model.cancelProcessing("weekly")
            #expect(model.followers.isEmpty)
        }
    }
}
