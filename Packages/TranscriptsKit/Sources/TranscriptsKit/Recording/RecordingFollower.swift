import FluidAudio
import Foundation
import os

/// Does the work of the final pass (`MeetingProcessor`) while a meeting is still being recorded, piece by piece, so only
/// a short rest is left when it ends.
///
/// It reads along in the recording's files, independent of capture and live transcript, and lets the models hear what is
/// new: where there is speech, the words, the voices. Now and then it runs the pass over all of the recording so far,
/// which prepares what depends on the whole, above all the voice of every line. What it learns is only ever a shortcut
/// (see `PreparedRecording`): the pass checks it against the finished recording and does the rest itself, everything if
/// need be. So when something goes wrong here, or the device is too warm to spare the work, the pass just takes longer.
public final class RecordingFollower: Sendable {
    private let task: Task<PreparedRecording, Never>
    private let idle = OSAllocatedUnfairLock(initialState: false)

    /// `channels`: the tracks being recorded. `pause` is how long to rest after a piece of work, as a multiple of the
    /// time it took: the live transcript uses the same models and comes first.
    public init(meetingId: String, channels: [Channel], database: AppDatabase, engine: SpeechEngine, thresholds: VoiceThresholds, pause: Double = RecordingFollower.usualPause) {
        task = Task.detached(priority: .utility) { [idle] in
            let work = FollowingWork(meetingId: meetingId, channels: channels, database: database, engine: engine, thresholds: thresholds)
            await work.run(pause: pause) { isIdle in idle.withLock { $0 = isIdle } }
            return work.prepared
        }
    }

    deinit { task.cancel() }

    /// On iPhone and iPad a recording often runs in the background, where the system ends apps that are too busy.
    public static let usualPause: Double = Platform.isMobile ? 3 : 1

    /// The microphone without the echo is kept in a temporary file of this name while a call is recorded.
    static let filePrefix = "transcripts-ahead-"

    /// Deletes the temporary files a crash or a quit left behind. One in use is written to every five minutes.
    static func removeLeftovers(in folder: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(filePrefix) {
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(written) > 3600 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Whether everything in the recording so far has been worked on. For tests.
    public var hasCaughtUp: Bool { idle.withLock { $0 } }

    /// The recording is over: no more work, the rest is for the pass.
    public func stop() { task.cancel() }

    /// What was prepared, once the piece of work under way is done.
    public func finish() async -> PreparedRecording {
        task.cancel()
        return await task.value
    }
}

/// The work of one `RecordingFollower`, done by its task alone.
private final class FollowingWork {
    /// A track to read along in: a file that grows.
    private final class Followed {
        let file: URL
        let known = KnownTrack()
        var speech: [ClosedRange<Double>] = []
        /// The file as long as it was heard.
        var audio: RecordedAudio?
        var speechSeconds: Double { LineSpeech.seconds(speech) }

        init(file: URL) { self.file = file }
    }

    let prepared = PreparedRecording()
    private let engine: SpeechEngine
    private let processor: MeetingProcessor
    private let meetingId: String
    private let thresholds: VoiceThresholds

    private let microphone: Followed
    private let system: Followed?
    /// The microphone without the call's echo, as far as it is cleaned. Only beside a call; otherwise the recording's own
    /// file is followed.
    private let cleanedFile: AudioFileWriter?
    private let cleaner = EchoCleaner()
    private var echo = MeetingProcessor.EchoLevels()

    /// How much of the recording the last run over all of it covered, how long that took and when it was over.
    private var lastRun: (samples: Int, duration: Duration, end: ContinuousClock.Instant)?

    /// New audio is heard this much at a time, at least and at most.
    private static let leastNews = 8 * KnownTrack.block
    private static let mostNews = 235 * KnownTrack.block // a minute
    /// A run over everything so far comes after this much new audio,
    private static let newsForRun = SpeechAudio.samples(120)
    /// and takes no more than one part in this many of the time.
    private static let shareOfRuns = 10

    init(meetingId: String, channels: [Channel], database: AppDatabase, engine: SpeechEngine, thresholds: VoiceThresholds) {
        self.meetingId = meetingId
        self.engine = engine
        self.thresholds = thresholds
        processor = MeetingProcessor(database: database, engine: engine)
        let raw = AppPaths.rawFile(for: meetingId, channel: .microphone)
        if channels.contains(.system) {
            system = Followed(file: AppPaths.rawFile(for: meetingId, channel: .system))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(RecordingFollower.filePrefix + UUID().uuidString + ".caf")
            cleanedFile = try? AudioFileWriter(url: file, encoding: .float)
            microphone = Followed(file: file)
        } else {
            system = nil
            cleanedFile = nil
            microphone = Followed(file: raw)
        }
        prepared.tracks[.microphone] = microphone.known
        prepared.tracks[.system] = system?.known
    }

    deinit {
        if let cleanedFile {
            cleanedFile.close()
            try? FileManager.default.removeItem(at: cleanedFile.url)
        }
    }

    func run(pause: Double, idle: (Bool) -> Void) async {
        let start = ContinuousClock.now
        var failures = 0
        while !Task.isCancelled {
            let pieceStart = ContinuousClock.now
            var worked = false
            do {
                worked = try await nextPiece()
                if worked { failures = 0 }
            } catch {
                if Task.isCancelled { break }
                failures += 1
                Log.audio.error("Working ahead of the recording's end failed: \(error.localizedDescription)")
                // What is known so far still counts.
                if failures == 5 { break }
            }
            idle(!worked)
            try? await Task.sleep(for: worked ? (ContinuousClock.now - pieceStart) * pause : .seconds(1))
        }
        Log.audio.info("Worked ahead for \((ContinuousClock.now - start).formatted(), privacy: .public): heard \(self.system?.known.heard ?? 0) and \(self.microphone.known.heard) samples, \(self.system?.known.words.count ?? 0) and \(self.microphone.known.words.count) windows of words, \(self.system?.known.turns.count ?? 0) and \(self.microphone.known.turns.count) of voices, \(self.system?.known.voiceCount ?? 0) and \(self.microphone.known.voiceCount) voices")
    }

    /// Does the next piece of work, a fraction of a second of it but for the runs over everything; false when there is
    /// none for now.
    private func nextPiece() async throws -> Bool {
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              await engine.isReady, let model = await engine.currentModel else { return false }
        prepared.use(model)
        if try cleanNextSection() { return true }
        for track in [system, microphone].compactMap({ $0 }) where try await hearNews(in: track) { return true }

        // Which models hear what is the pass's decision (see `MeetingProcessor.transcript`); here it can still change.
        let isCall = (system?.speechSeconds ?? 0) >= MeetingProcessor.minimumCallSpeech
        if isCall, let system, let audio = system.audio {
            if try await engine.transcribeNextWindow(of: audio, into: system.known.words, model: model) { return true }
            if try await diarizeNext(in: system, audio) { return true }
        }
        if microphone.speechSeconds >= MeetingProcessor.minimumSpeech, let audio = microphone.audio {
            if try await engine.transcribeNextWindow(of: audio, into: microphone.known.words, model: model) { return true }
            if !isCall, try await diarizeNext(in: microphone, audio) { return true }
        }
        return try await runOverEverything()
    }

    private func diarizeNext(in track: Followed, _ audio: RecordedAudio) async throws -> Bool {
        guard let more = try await engine.diarizeNextWindows(of: audio, after: track.known.turns) else { return false }
        track.known.turns = more
        return true
    }

    /// Listens to what is new in a track.
    private func hearNews(in track: Followed) async throws -> Bool {
        // Not there yet, or being replaced: nothing new.
        guard let file = try? RecordedAudio(url: track.file) else { return false }
        let heard = track.known.heard
        let news = min(file.sampleCount - heard, Self.mostNews) / KnownTrack.block * KnownTrack.block
        guard news >= Self.leastNews else { return false }
        let samples = try file.samples(in: heard..<heard + news)
        let speech = try await engine.listen(to: samples, after: track.known.speech)
        let regions = try await engine.speechRegions(of: speech)
        track.known.add(samples)
        track.known.speech = speech
        track.speech = regions
        track.audio = try RecordedAudio(url: track.file, limit: track.known.heard)
        return true
    }

    /// Takes the echo out of the next five minutes, once they are there.
    private func cleanNextSection() throws -> Bool {
        guard let system, let cleanedFile,
              let microphone = try? RecordedAudio(url: AppPaths.rawFile(for: meetingId, channel: .microphone)),
              let call = try? RecordedAudio(url: system.file) else { return false }
        let end = cleaner.samplesForNextSection
        guard min(microphone.sampleCount, call.sampleCount) >= end else { return false }
        let base = cleaner.neededFrom, start = cleaner.cleaned
        let raw = try microphone.samples(in: base..<end), reference = try call.samples(in: base..<end)
        let cleaned = cleaner.clean(raw, reference, from: base, isWhole: false)
        try cleanedFile.write(cleaned)
        // Sections are whole numbers of the frames the levels are measured in.
        let section = start - base..<start - base + cleaned.count
        echo.raw += MicrophoneWords.levels(Array(raw[section]))
        echo.cleaned += MicrophoneWords.levels(cleaned)
        echo.call += MicrophoneWords.levels(Array(reference[section]))
        return true
    }

    /// Runs the pass over the recording so far, for what depends on all of it.
    private func runOverEverything() async throws -> Bool {
        let heard = max(system?.known.heard ?? 0, microphone.known.heard)
        guard heard - (lastRun?.samples ?? 0) >= Self.newsForRun else { return false }
        if let lastRun, ContinuousClock.now - lastRun.end < lastRun.duration * Self.shareOfRuns { return false }
        let start = ContinuousClock.now
        var tracks: [Channel: MeetingProcessor.Track] = [:]
        if let system, let audio = system.audio { tracks[.system] = .init(audio: audio, speech: system.speech, known: system.known) }
        if let audio = microphone.audio { tracks[.microphone] = .init(audio: audio, speech: microphone.speech, known: microphone.known) }
        _ = try await processor.transcript(of: tracks, echo: cleaner.foundEcho ? echo : nil, isImport: false,
                                           context: processor.context(for: meetingId, thresholds: thresholds), ahead: true) { _, _ in }
        lastRun = (heard, ContinuousClock.now - start, .now)
        Log.audio.info("Ran ahead over \(SpeechAudio.seconds(heard), format: .fixed(precision: 0)) s in \((ContinuousClock.now - start).formatted(), privacy: .public)")
        return true
    }
}
