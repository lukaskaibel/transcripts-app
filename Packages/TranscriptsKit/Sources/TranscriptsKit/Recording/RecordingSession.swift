import Foundation
import Observation
import os

/// Recording time that stands still while paused. Safe to read from any thread.
final class RecordingClock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var startedAt: TimeInterval?
    private var pausedAt: TimeInterval?
    private var pausedTotal: TimeInterval = 0
    /// Recorded before, when a stopped meeting is recorded further.
    private var offset: TimeInterval = 0

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(at offset: TimeInterval = 0) {
        lock.withLock {
            startedAt = Self.now()
            self.offset = offset
        }
    }

    func pause() { lock.withLock { if pausedAt == nil { pausedAt = Self.now() } } }

    func resume() {
        lock.withLock {
            if let pausedAt {
                pausedTotal += Self.now() - pausedAt
                self.pausedAt = nil
            }
        }
    }

    var isPaused: Bool { lock.withLock { pausedAt != nil } }

    /// Seconds recorded so far, pauses left out.
    var elapsed: TimeInterval {
        lock.withLock {
            guard let startedAt else { return offset }
            let end = pausedAt ?? Self.now()
            return offset + max(0, end - startedAt - pausedTotal)
        }
    }
}

/// A line of the live transcript.
public struct LiveLine: Identifiable, Equatable, Sendable {
    public var id: String
    public var speakerKey: String
    public var channel: Channel
    public var start: Double
    public var end: Double
    public var text: String
    public var isPartial: Bool
    /// The same while a line is being spoken and once it is final, so the transcript on screen carries on with the line
    /// instead of taking one away and putting another in its place.
    public var flow: String
    /// Its words were on screen already, as part of the utterance before it was split between two voices.
    public var wasShown = false

    public init(id: String, speakerKey: String, channel: Channel, start: Double, end: Double, text: String, isPartial: Bool, flow: String? = nil, wasShown: Bool = false) {
        self.id = id
        self.speakerKey = speakerKey
        self.channel = channel
        self.start = start
        self.end = end
        self.text = text
        self.isPartial = isPartial
        self.flow = flow ?? "line-\(id)"
        self.wasShown = wasShown
    }
}

/// A voice heard so far in the running meeting.
public struct LiveVoice: Equatable, Sendable {
    public var key: String
    public var label: String
    public var personId: String?
    public var name: String?
    /// A name heard in the conversation that could be this voice ("hier ist Paula").
    public var suggestedName: String?
    public var speech: Double
}

/// Something wrong with the microphone during a recording.
public enum MicrophoneProblem: Equatable, Sendable {
    /// Samples arrive, but every one is exactly zero: the microphone is muted, or macOS hands out silence. The
    /// capture starts itself again meanwhile (see `MicrophoneCapture`).
    case silent
    /// Nothing arrives at all, not even after restarting the capture.
    case noSignal

    public var message: String {
        switch self {
        case .silent:
            #if os(macOS)
            String(localized: "Vom Mikrofon kommt nur Stille. Transcripts startet es immer wieder neu. Ist es in den Systemeinstellungen unter Ton → Eingang stummgeschaltet oder ganz leise?")
            #else
            String(localized: "Vom Mikrofon kommt nur Stille. Transcripts startet es immer wieder neu. Hält gerade eine andere App das Mikrofon, ein Anruf etwa?")
            #endif
        case .noSignal: String(localized: "Das Mikrofon liefert nichts. Prüfe das Eingabegerät in den Einstellungen unter Aufnahme.")
        }
    }

    public var shortMessage: String {
        switch self {
        case .silent: String(localized: "Vom Mikrofon kommt nur Stille")
        case .noSignal: String(localized: "Mikrofon liefert nichts")
        }
    }
}

/// A moment flagged during the recording.
public struct LiveMarker: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var time: Double
    public var text: String
}

/// One running recording: microphone and call audio into files, plus the live transcript.
@MainActor
@Observable
public final class RecordingSession {
    public enum State: Equatable, Sendable {
        case starting
        case recording
        case paused
        case stopping
        case stopped
    }

    public let meetingId: String
    public let startedAt: Date
    public private(set) var state: State = .starting
    public var title: String
    public private(set) var source: String?
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var microphoneLevel: Float = 0
    public private(set) var systemLevel: Float = 0
    /// When the demo's made-up conversation started, for its waveform.
    @ObservationIgnored private(set) var demoSpeechSince: Date?
    public private(set) var lines: [LiveLine] = []
    public private(set) var partials: [Channel: LiveLine] = [:]
    public private(set) var voices: [String: LiveVoice] = [:]
    public private(set) var markers: [LiveMarker] = []
    /// True when the call audio has stayed silent although other apps were playing sound.
    public private(set) var systemAudioSeemsBlocked = false
    public private(set) var microphoneProblem: MicrophoneProblem?
    public private(set) var errorMessage: String?
    public let capturesSystemAudio: Bool
    /// Where this recording starts in the meeting: 0, or the length of what was recorded before, when a stopped
    /// meeting is recorded further.
    public private(set) var offset: TimeInterval = 0

    private let database: AppDatabase
    private let engine: SpeechEngine
    let clock = RecordingClock()
    private let microphone: AudioSource
    private let system: AudioSource
    private var channelTasks: [Task<Void, Never>] = []
    private var continuations: [Channel: AsyncStream<CapturedChunk>.Continuation] = [:]
    private var transcribers: [Channel: LiveTranscriber] = [:]
    private var tracker: LiveSpeakerTracker
    private var library: VoiceLibrary
    private var people: [String: Person]
    private let attendees: [Attendee]
    private let thresholds: VoiceThresholds
    private var timer: Task<Void, Never>?
    /// Works ahead of the pass over the finished recording, which `AppModel` hands it to.
    @ObservationIgnored public private(set) var follower: RecordingFollower?
    private var silentSystemSeconds = 0
    /// Whether the call side delivered any sound in this recording: then macOS lets the app listen.
    public private(set) var systemAudioHeard = false
    private let callAudioWorkedBefore: Bool
    /// The meeting as it was stopped, when this session records more of it.
    private let previous: MeetingDetail?
    /// The voices of the part recorded before. Known, so new voices get keys and numbers of their own, but no new line
    /// goes to one of them live: the pass afterwards keeps the names the user gave them by time, and would take a
    /// live guess for one of their lines.
    @ObservationIgnored private var earlierKeys: Set<String> = []
    /// The voice tracker's keys as this session's, where the part before has the tracker's keys already.
    @ObservationIgnored private var trackerKeys: [String: String] = [:]

    public struct Configuration: Sendable {
        public var microphoneUID: String?
        public var captureSystemAudio: Bool
        public var thresholds: VoiceThresholds
        /// The call's sound came through in an earlier recording: silence at the start is then more likely a call in
        /// which nobody talks yet than a missing permission.
        public var callAudioWorkedBefore: Bool

        public init(microphoneUID: String? = nil, captureSystemAudio: Bool = true, thresholds: VoiceThresholds = .standard, callAudioWorkedBefore: Bool = false) {
            self.microphoneUID = microphoneUID
            self.captureSystemAudio = captureSystemAudio
            self.thresholds = thresholds
            self.callAudioWorkedBefore = callAudioWorkedBefore
        }
    }

    /// `sources` replaces the microphone and the system audio tap, for tests that play files instead.
    /// `library` is everyone's voice as the app knows it; loaded from the database when not given.
    /// `previous` is the meeting as it was stopped, to record more of it: its audio comes first in the new files, and
    /// the live transcript goes on from its transcript.
    public init(meeting: Meeting, database: AppDatabase, engine: SpeechEngine = .shared, configuration: Configuration, library: VoiceLibrary? = nil, sources: [Channel: AudioSource]? = nil, continuing previous: MeetingDetail? = nil) {
        meetingId = meeting.id
        startedAt = meeting.startedAt
        title = meeting.title
        source = meeting.source
        self.database = database
        self.engine = engine
        thresholds = configuration.thresholds
        callAudioWorkedBefore = configuration.callAudioWorkedBefore
        self.previous = previous
        tracker = LiveSpeakerTracker(threshold: configuration.thresholds.sameSpeaker)
        self.library = library ?? VoiceLibrary(samples: (try? database.voiceSamples()) ?? [])
        people = Dictionary(uniqueKeysWithValues: ((try? database.people()) ?? []).map { ($0.id, $0) })
        attendees = meeting.attendees
        // iPhone and iPad record the room through the microphone; only the Mac can tap a call's sound.
        capturesSystemAudio = configuration.captureSystemAudio && (sources == nil || sources?[.system] != nil) && !Platform.isMobile
        if let sources {
            microphone = sources[.microphone] ?? FileAudioSource.silent
            system = sources[.system] ?? FileAudioSource.silent
        } else {
            let capture = MicrophoneCapture()
            capture.deviceUID = configuration.microphoneUID
            microphone = capture
            #if os(macOS)
            system = SystemAudioCapture()
            #else
            system = FileAudioSource.silent
            #endif
        }
        if let previous { continueTranscript(from: previous) }
    }

    /// The transcript, the voices and the markers of the part recorded before, for the live transcript to go on from.
    private func continueTranscript(from previous: MeetingDetail) {
        lines = previous.segments.map { segment in
            LiveLine(id: "\(segment.id ?? 0)", speakerKey: segment.speakerKey, channel: segment.channel, start: segment.start, end: segment.end, text: segment.text, isPartial: false)
        }
        for speaker in previous.speakers {
            voices[speaker.key] = LiveVoice(
                key: speaker.key, label: speaker.label, personId: speaker.personId, name: speaker.personId.flatMap { people[$0]?.name },
                suggestedName: nil, speech: speaker.talkTime
            )
            // Their voices tell the call coming back through the speakers from the user.
            if let embedding = speaker.embedding { liveEmbeddings[speaker.key] = [Float](embeddingData: embedding) }
        }
        earlierKeys = Set(previous.speakers.map(\.key)).subtracting([MeetingSpeaker.meKey])
        markers = previous.markers.map { LiveMarker(id: $0.id ?? 0, time: $0.time, text: $0.text) }
    }

    // MARK: Lifecycle

    public func start() async throws {
        let channels: [Channel] = capturesSystemAudio ? [.microphone, .system] : [.microphone]
        // Recording more of a stopped meeting: what was recorded before goes first into the new files.
        let earlier = previous == nil ? [:] : try EarlierAudio.setAside(meetingId: meetingId, channels: channels)
        var writers: [Channel: AudioFileWriter] = [:]
        do {
            for channel in channels {
                writers[channel] = try AudioFileWriter(url: AppPaths.rawFile(for: meetingId, channel: channel), encoding: .pcm)
            }
            if previous != nil {
                let files = writers
                offset = try await Task.detached(priority: .userInitiated) { try EarlierAudio.copy(earlier, into: files) }.value
            }
        } catch {
            for writer in writers.values { writer.close() }
            EarlierAudio.restore(earlier, meetingId: meetingId)
            throw error
        }
        if previous != nil { EarlierAudio.finish(earlier, meetingId: meetingId) }
        // Through speakers the microphone hears the call as well: its echo comes out before anyone transcribes it. Both
        // tracks go there, one piece at a time.
        let (echoed, echoedContinuation) = AsyncStream<(channel: Channel, samples: [Float]?)>.makeStream(bufferingPolicy: .unbounded)
        for channel in channels {
            guard let writer = writers[channel] else { continue }
            let (stream, continuation) = AsyncStream<CapturedChunk>.makeStream(bufferingPolicy: .unbounded)
            continuations[channel] = continuation
            // The microphone's own voice is only needed to tell the user apart from the call coming back through
            // the speakers; in a room (and on iPhone and iPad) everyone talks into the microphone.
            let transcriber = LiveTranscriber(channel: channel, engine: engine, measuresVoice: channel == .system || capturesSystemAudio) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            transcribers[channel] = transcriber
            let onLevel: @Sendable (Float, Bool) -> Void = { [weak self] level, silent in
                Task { @MainActor in self?.setLevel(level, silent: silent, for: channel) }
            }
            // The live transcriber gets the samples through a queue of its own: speech recognition can fall behind
            // (on iPhone and iPad most of all), and the file and the level, which the waveform shows, must not wait.
            let (speech, speechContinuation) = AsyncStream<LiveEchoCanceller.Heard>.makeStream(bufferingPolicy: .unbounded)
            let hasEcho = channel == .microphone && capturesSystemAudio
            let onSpeech: @Sendable ([Float]?) -> Void = { [capturesSystemAudio] samples in
                if capturesSystemAudio { echoedContinuation.yield((channel, samples)) }
                guard !hasEcho else { return }
                if let samples { speechContinuation.yield(.init(cleaned: samples)) } else { speechContinuation.finish() }
            }
            channelTasks.append(Task.detached(priority: .userInitiated) { [clock] in
                await Self.pump(stream, channel: channel, writer: writer, speech: onSpeech, clock: clock, level: onLevel)
            })
            if hasEcho {
                channelTasks.append(Task.detached(priority: .userInitiated) {
                    await Self.takeOutEcho(of: echoed, into: speechContinuation)
                })
            }
            channelTasks.append(Task.detached(priority: .userInitiated) {
                for await samples in speech { await transcriber.feed(samples) }
            })
        }

        let continuations = continuations
        let clock = clock
        // Stamped when they arrive, not when the pump gets to them: the pump can fall behind on a busy device,
        // and judged by the time it catches up, a channel would look short of samples and get silence padded in
        // that never was.
        microphone.onSamples = { samples in
            continuations[.microphone]?.yield(CapturedChunk(samples: samples, elapsed: clock.elapsed, paused: clock.isPaused))
        }
        system.onSamples = { samples in
            continuations[.system]?.yield(CapturedChunk(samples: samples, elapsed: clock.elapsed, paused: clock.isPaused))
        }

        clock.start(at: offset)
        elapsed = offset
        lastMicrophoneSignal = Date()
        do {
            try microphone.start()
        } catch {
            stopCaptures()
            // The files closed, with what was recorded before still in them.
            for task in channelTasks { await task.value }
            throw error
        }
        if capturesSystemAudio {
            do {
                try system.start()
            } catch {
                // The call side is a bonus; a failed tap must not cost the user their own recording.
                errorMessage = error.localizedDescription
            }
        }
        state = .recording
        startTimer()
        follower = RecordingFollower(meetingId: meetingId, channels: channels, database: database, engine: engine, thresholds: thresholds)
    }

    public func pause() {
        guard state == .recording else { return }
        clock.pause()
        state = .paused
        Task { for transcriber in transcribers.values { await transcriber.finish() } }
    }

    public func resume() {
        guard state == .paused else { return }
        clock.resume()
        lastMicrophoneSignal = Date()
        microphoneZerosSince = nil
        state = .recording
    }

    /// Where the last words heard ended, in the meeting's time: now, while someone is speaking; nil before anyone spoke.
    public var lastSpeechTime: TimeInterval? {
        if !partials.isEmpty { return elapsed }
        return lines.map(\.end).max()
    }

    /// Stops capturing and waits until every sample is in the files and the live transcript. `end` cuts the recording
    /// back to that time of the meeting (when the meeting was over before the recording): the audio after it, and what
    /// the live transcript heard there, are dropped.
    public func stop(cuttingAt end: TimeInterval? = nil) async {
        guard state == .recording || state == .paused else { return }
        state = .stopping
        timer?.cancel()
        follower?.stop()
        stopCaptures()
        for task in channelTasks { await task.value }
        for transcriber in transcribers.values { await transcriber.finish() }
        // Let the last live events land before the meeting is handed on.
        try? await Task.sleep(for: .milliseconds(150))
        // Played-back files run faster than the clock; the files themselves know their length.
        let written = Channel.allCases.compactMap { AppPaths.existingAudio(for: meetingId, channel: $0) }.map(SpeechAudio.duration).max() ?? 0
        elapsed = max(clock.elapsed, written)
        if let end, end < elapsed {
            // Never into what was recorded before, when this recording went on from an earlier part.
            let end = max(end, offset)
            let files = Channel.allCases.map { AppPaths.rawFile(for: meetingId, channel: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            await Task.detached(priority: .userInitiated) {
                for file in files {
                    do { try AudioFileWriter.cut(file, to: end) } catch { Log.audio.error("Cutting the recording failed: \(error.localizedDescription)") }
                }
            }.value
            try? database.dropRecording(of: meetingId, after: end)
            lines.removeAll { $0.start >= end }
            markers.removeAll { $0.time > end }
            elapsed = end
        }
        let duration = elapsed
        try? database.update(meetingId: meetingId) { meeting in
            meeting.duration = duration
            meeting.status = .processing
        }
        state = .stopped
    }

    private func stopCaptures() {
        microphone.stop()
        system.stop()
        for continuation in continuations.values { continuation.finish() }
    }

    /// Samples as a capture delivered them, with the recording time they arrived at.
    struct CapturedChunk: Sendable {
        var samples: [Float]
        var elapsed: TimeInterval
        var paused: Bool
    }

    /// Hands the microphone on without the call's echo, once both tracks are there (see `LiveEchoCanceller`). A track's
    /// end comes as nil; with the microphone's, everything is over.
    private nonisolated static func takeOutEcho(of tracks: AsyncStream<(channel: Channel, samples: [Float]?)>, into speech: AsyncStream<LiveEchoCanceller.Heard>.Continuation) async {
        let canceller = LiveEchoCanceller()
        for await (channel, samples) in tracks {
            guard let samples else {
                if channel == .microphone { break }
                continue
            }
            let ready = channel == .microphone ? canceller.hear(microphone: samples) : canceller.hear(call: samples)
            if !ready.cleaned.isEmpty { speech.yield(ready) }
        }
        speech.yield(canceller.finish())
        speech.finish()
    }

    /// Moves one channel's samples from the capture to the file, the level and the live transcriber's queue. `speech`
    /// gets nil at the end.
    private nonisolated static func pump(
        _ stream: AsyncStream<CapturedChunk>,
        channel: Channel,
        writer: AudioFileWriter,
        speech: @Sendable ([Float]?) -> Void,
        clock: RecordingClock,
        level: @escaping @Sendable (_ level: Float, _ silent: Bool) -> Void
    ) async {
        var lastLevel = Date.distantPast
        var peak: Float = 0
        // Exact zeros, not just quiet: what macOS delivers to an app it doesn't let listen.
        var onlyZeros = true
        for await captured in stream {
            if captured.paused { continue }
            let chunk = captured.samples
            var samples = chunk
            // A capture that hiccupped (device switch, tap restart) is padded with silence so both
            // channels stay on the same timeline.
            let expected = SpeechAudio.samples(captured.elapsed)
            let behind = expected - (writer.samplesWritten + samples.count)
            if behind > SpeechAudio.samples(0.5) {
                samples = [Float](repeating: 0, count: behind) + samples
            }
            try? writer.write(samples)
            peak = max(peak, SpeechAudio.meterLevel(chunk))
            if onlyZeros, SpeechAudio.rms(chunk) > 0 { onlyZeros = false }
            if Date().timeIntervalSince(lastLevel) > 0.08 {
                level(peak, onlyZeros)
                peak = 0
                onlyZeros = true
                lastLevel = Date()
            }
            speech(samples)
        }
        speech(nil)
        writer.close()
        level(0, false)
    }

    private func startTimer() {
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.elapsed = self.clock.elapsed
                self.checkMicrophone()
                self.checkSystemAudio()
            }
        }
    }

    private var lastSystemCheck = Date()

    private func checkSystemAudio() {
        guard capturesSystemAudio, state == .recording, Date().timeIntervalSince(lastSystemCheck) >= 5 else { return }
        lastSystemCheck = Date()
        // Sound from the call once, and macOS lets the app listen: a call that is quiet afterwards is just quiet.
        if systemAudioHeard || systemLevel > 0.001 {
            silentSystemSeconds = 0
            systemAudioSeemsBlocked = false
            return
        }
        #if os(macOS)
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let othersPlaying = AudioSystem.processes().contains { $0.isRunningOutput && $0.pid != ownPid }
        silentSystemSeconds = othersPlaying ? silentSystemSeconds + 5 : 0
        systemAudioSeemsBlocked = Self.callSeemsBlocked(silentSeconds: silentSystemSeconds, workedBefore: callAudioWorkedBefore)
        #endif
    }

    /// Whether the call's sound has been silent long enough, while other apps play sound, for the app to be probably
    /// not allowed to listen. A call app keeps its sound running while everyone waits for the meeting to begin: where
    /// the call's sound came through before, that's what a silent start most likely is.
    nonisolated static func callSeemsBlocked(silentSeconds: Int, workedBefore: Bool) -> Bool {
        silentSeconds >= (workedBefore ? 90 : 20)
    }

    private var lastMicrophoneSignal = Date()
    private var microphoneZerosSince: Date?

    /// Silence for a few seconds is a pause in talking; exact zeros, or nothing at all, is a broken microphone. Zeros
    /// only count after a while: the capture starts itself again after 3 s of them, which usually helps.
    private func checkMicrophone() {
        guard state == .recording else { return }
        let now = Date()
        if now.timeIntervalSince(lastMicrophoneSignal) > 5 {
            microphoneProblem = .noSignal
        } else if let since = microphoneZerosSince, now.timeIntervalSince(since) > 8 {
            microphoneProblem = .silent
        } else {
            microphoneProblem = nil
        }
    }

    private func setLevel(_ level: Float, silent: Bool, for channel: Channel) {
        switch channel {
        case .microphone:
            microphoneLevel = level
            lastMicrophoneSignal = Date()
            if silent {
                if microphoneZerosSince == nil { microphoneZerosSince = Date() }
            } else {
                microphoneZerosSince = nil
            }
        case .system:
            systemLevel = level
            // Not the level the pump reports when it ends (0 and not silent).
            if !silent, state == .recording { systemAudioHeard = true }
        }
    }

    // MARK: Live transcript

    /// What the live transcriber noticed. Not private, so the tests can hand it events.
    func handle(_ event: LiveEvent) {
        switch event {
        case .partial(let channel, let time, let text):
            // The live transcriber counts from where this recording started.
            let start = time + offset
            let key = channel == .microphone ? MeetingSpeaker.meKey : (currentSystemKey ?? "S?")
            if partials[channel] == nil || utterances[channel]?.start != start {
                utteranceCount += 1
                utterances[channel] = Utterance(start: start, flow: "utterance-\(utteranceCount)")
            }
            if channel == .microphone, repeatsTheCall(text, from: start, to: .infinity) {
                // Its utterance stays: once it says something of its own, it shows where it began.
                partials[channel] = nil
                return
            }
            partials[channel] = LiveLine(id: "partial-\(channel.rawValue)", speakerKey: key, channel: channel, start: start, end: start, text: text, isPartial: true, flow: utterances[channel]?.flow)
            if channel == .system { dropWhatTheCallSaid(since: start) }
        case .silence(let channel):
            partials[channel] = nil
            utterances[channel] = nil
        case .final(let channel, let from, let to, let text, let speaker, let embedding, let voice):
            let start = from + offset, end = to + offset
            partials[channel] = nil
            var key: String
            if channel == .microphone {
                key = MeetingSpeaker.meKey
            } else if let speaker {
                // The live diarizer keeps its IDs for the session; give them our own numbering.
                if let known = diarizerKeys[speaker] {
                    key = known
                } else {
                    key = nextVoiceKey()
                    diarizerKeys[speaker] = key
                }
                if let embedding { liveEmbeddings[key] = embedding }
            } else if let embedding {
                key = liveKey(tracker.assign(embedding, duration: end - start))
            } else {
                key = currentSystemKey ?? liveKey(tracker.voices.first?.key ?? "S1")
            }
            if channel == .system {
                key = checked(key, voice: voice, text: text)
            }
            if channel == .system { currentSystemKey = key }
            if isEcho(channel: channel, text: text, start: start, end: end) || soundsLikeTheCall(channel: channel, voice: voice) { return }
            addVoiceIfNeeded(key, channel: channel, speech: end - start)
            let segment = try? database.appendSegment(Segment(meetingId: meetingId, speakerKey: key, channel: channel, start: start, end: end, text: text))
            // The first line of an utterance carries on as the line that was being spoken.
            let utterance = utterances[channel].flatMap { start >= $0.start - 0.5 ? $0 : nil }
            let line = LiveLine(id: "\(segment?.id ?? Int64(lines.count))", speakerKey: key, channel: channel, start: start, end: end, text: text, isPartial: false,
                                flow: utterance?.isTaken == false ? utterance?.flow : nil, wasShown: utterance?.isTaken == true)
            utterances[channel]?.isTaken = true
            let index = lines.lastIndex { $0.start <= start }.map { $0 + 1 } ?? 0
            lines.insert(line, at: index)
            if channel == .system {
                nameVoice(key)
                dropWhatTheCallSaid(since: start)
            }
            lookForNames()
        }
    }

    /// What is being said on a channel right now, or was last: the line it shows as.
    private struct Utterance {
        var start: Double
        var flow: String
        /// A final line has taken its place on screen.
        var isTaken = false
    }

    private var utterances: [Channel: Utterance] = [:]
    private var utteranceCount = 0

    private var currentSystemKey: String?
    private var diarizerKeys: [String: String] = [:]
    private var liveEmbeddings: [String: [Float]] = [:]

    private func nextVoiceKey() -> String {
        var number = 1
        while voices["S\(number)"] != nil || diarizerKeys.values.contains("S\(number)") || trackerKeys.values.contains("S\(number)") { number += 1 }
        return "S\(number)"
    }

    /// A key of the voice tracker as a key of this session: the same, unless the meeting goes on from a part recorded
    /// before, whose voices have the tracker's keys already.
    private func liveKey(_ trackerKey: String) -> String {
        guard previous != nil else { return trackerKey }
        if let key = trackerKeys[trackerKey] { return key }
        let key = nextVoiceKey()
        trackerKeys[trackerKey] = key
        return key
    }

    /// The voice a line of the call belongs to, after checking it on its own (see `LiveLineCheck`).
    private func checked(_ key: String, voice: [Float]?, text: String) -> String {
        let outcome = LiveLineCheck.check(
            key: key, voice: voice, text: text, voices: earlierKeys.isEmpty ? voices : voices.filter { !earlierKeys.contains($0.key) }, library: library,
            names: people.mapValues(\.name), me: people.values.first(where: \.isMe)?.id,
            thresholds: thresholds, finder: NameEvidenceFinder(knownNames: people.values.map(\.name))
        )
        switch outcome {
        case .keep:
            return key
        case .move(let other):
            return other
        case .newVoice(let personId, let spokenName):
            let suggestedName = spokenName.map { resolve($0).name }
            let newKey = nextVoiceKey()
            let label = Strings.speakerLabel(voices.values.filter { $0.key != MeetingSpeaker.meKey }.count + 1)
            let person = personId.flatMap { people[$0] }
            voices[newKey] = LiveVoice(key: newKey, label: label, personId: person?.id, name: person?.name, suggestedName: suggestedName, speech: 0)
            try? database.save(MeetingSpeaker(
                meetingId: meetingId, key: newKey, label: label, personId: person?.id,
                assignment: person == nil ? .unknown : .automatic, channel: .system
            ))
            return newKey
        }
    }

    /// The best current picture of a live voice.
    private func centroid(of key: String) -> [Float]? {
        liveEmbeddings[key] ?? tracker.centroid(of: key)
    }

    /// A line of the microphone whose voice is the call's, not the user's (speakers instead of headphones).
    private func soundsLikeTheCall(channel: Channel, voice: [Float]?) -> Bool {
        // Without a call there is nothing to come back through the speakers: everyone in the room talks into the
        // microphone, the people the app knows too.
        guard channel == .microphone, capturesSystemAudio, let voice else { return false }
        let me = people.values.first(where: \.isMe)?.id
        let user = me.flatMap { library.similarity(voice, to: $0) }
        let callVoices = voices.keys.filter { $0 != MeetingSpeaker.meKey }.compactMap { centroid(of: $0) }
        let known = library.rank(voice, excluding: me.map { [$0] } ?? []).first?.similarity
        guard let call = (callVoices.map { VoiceMath.cosine(voice, $0) } + [known].compactMap { $0 }).max() else { return false }
        return LiveLineCheck.isEchoOfCall(user: user, call: call)
    }

    /// The call played through speakers and came back into the microphone: don't show it twice. `LiveEchoCanceller` keeps
    /// it out of the microphone; this is for the first seconds, before it knows the echo.
    private func isEcho(channel: Channel, text: String, start: Double, end: Double) -> Bool {
        channel == .microphone && repeatsTheCall(text, from: start, to: end)
    }

    /// Whether the call said the same around that time, or is saying it right now.
    private func repeatsTheCall(_ text: String, from start: Double, to end: Double) -> Bool {
        var theirs = lines.filter { $0.channel == .system && $0.end >= start - 1.5 && $0.start <= end + 1.5 }.map(\.text)
        if let speaking = partials[.system], speaking.start <= end + 1.5 { theirs.append(speaking.text) }
        return LiveLineCheck.repeats(text, of: theirs)
    }

    /// The microphone's line is often there before the call's, which takes longer (its voices are told apart): what the
    /// call turns out to have said goes from the user's side again. Not a line of a few words: "Ja, genau" is an answer
    /// as well as an echo.
    private func dropWhatTheCallSaid(since start: Double) {
        if let mine = partials[.microphone], repeatsTheCall(mine.text, from: mine.start, to: .infinity) { partials[.microphone] = nil }
        let echoes = lines.suffix(12).filter {
            $0.channel == .microphone && $0.start >= offset && $0.end >= start - 1.5 && $0.text.split(separator: " ").count >= 4
                && repeatsTheCall($0.text, from: $0.start, to: $0.end)
        }
        for line in echoes {
            lines.removeAll { $0.id == line.id }
            voices[line.speakerKey]?.speech -= line.end - line.start
            if let id = Int64(line.id) { try? database.deleteSegment(id) }
        }
    }

    private func addVoiceIfNeeded(_ key: String, channel: Channel, speech: Double) {
        if var voice = voices[key] {
            voice.speech += speech
            voices[key] = voice
            return
        }
        let isMe = key == MeetingSpeaker.meKey
        let label = isMe ? Strings.meLabel : Strings.speakerLabel(voices.values.filter { $0.key != MeetingSpeaker.meKey }.count + 1)
        var voice = LiveVoice(key: key, label: label, personId: nil, name: nil, suggestedName: nil, speech: speech)
        if isMe, let me = people.values.first(where: \.isMe) {
            voice.personId = me.id
        }
        voices[key] = voice
        try? database.save(MeetingSpeaker(
            meetingId: meetingId, key: key, label: label, personId: voice.personId,
            assignment: isMe ? .confirmed : .unknown, channel: channel
        ))
    }

    /// Recognises a voice of the call against the library once there is enough of it.
    private func nameVoice(_ key: String) {
        guard var voice = voices[key], voice.personId == nil, voice.speech >= 3, let centroid = centroid(of: key) else { return }
        let me = people.values.first(where: \.isMe)?.id
        let matches = library.rank(centroid, excluding: me.map { [$0] } ?? [])
        guard let best = matches.first, best.similarity >= thresholds.automatic,
              best.similarity - (matches.dropFirst().first?.similarity ?? 0) >= thresholds.margin,
              let person = people[best.personId] else { return }
        voice.personId = person.id
        voice.name = person.name
        voices[key] = voice
        try? database.save(MeetingSpeaker(
            meetingId: meetingId, key: key, label: voice.label, personId: person.id, assignment: .automatic,
            confidence: Double(best.similarity), talkTime: voice.speech, channel: .system
        ))
    }

    /// Looks at the last lines for introductions and names, to offer "save as Paula".
    private func lookForNames() {
        let recentLines = lines.suffix(8).map { SpokenLine(speakerKey: $0.speakerKey, text: $0.text) }
        let finder = NameEvidenceFinder(knownNames: people.values.map(\.name))
        let guesses = NameEvidenceFinder.guesses(from: finder.clues(in: Array(recentLines)))
        for (key, keyGuesses) in guesses where key != MeetingSpeaker.meKey {
            guard var voice = voices[key], voice.personId == nil, let best = keyGuesses.first, best.score >= 1.2 else { continue }
            voice.suggestedName = resolve(best.name).name
            voices[key] = voice
        }
    }

    /// A spoken name as the app knows it: a person it knows ("Thomas" is Thomas Klein), the calendar's
    /// spelling of an invitee, or as said.
    private func resolve(_ spoken: String) -> (person: Person?, name: String, email: String?) {
        let identifier = SpeakerIdentifier(library: VoiceLibrary(), people: Array(people.values), attendees: attendees, thresholds: thresholds) { $0 }
        if let person = identifier.person(named: spoken) { return (person, person.name, person.email) }
        if let attendee = identifier.attendee(named: spoken) { return (nil, attendee.personName, attendee.email) }
        return (nil, spoken, nil)
    }

    /// The user accepted a name for a live voice: remember the person and their voice right away.
    public func confirm(_ key: String, as name: String) {
        guard var voice = voices[key] else { return }
        let resolved = resolve(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !resolved.name.isEmpty else { return }
        let person: Person
        if let existing = resolved.person {
            person = existing
        } else {
            person = Person(name: resolved.name, email: resolved.email)
            try? database.save(person)
            people[person.id] = person
        }
        // Recognised from now on in this meeting; after it, the confirmed name carries over to the voice's
        // lines in the final transcript, and they teach the app the voice.
        if let centroid = centroid(of: key) {
            library.add(centroid, to: person.id, duration: voice.speech, meetingId: meetingId)
        }
        voice.personId = person.id
        voice.name = person.name
        voice.suggestedName = nil
        voices[key] = voice
        try? database.save(MeetingSpeaker(
            meetingId: meetingId, key: key, label: voice.label, personId: person.id, assignment: .confirmed,
            confidence: 1, talkTime: voice.speech, channel: .system
        ))
    }

    public func dismissSuggestion(for key: String) {
        voices[key]?.suggestedName = nil
    }

    public func displayName(for key: String) -> String {
        guard let voice = voices[key] else { return key == MeetingSpeaker.meKey ? Strings.me : key }
        return voice.name ?? Strings.label(voice.label)
    }

    // MARK: Markers

    @discardableResult
    public func addMarker(_ text: String) -> LiveMarker? {
        // The demo's recording has its time without a running clock.
        let time = max(clock.elapsed, elapsed)
        guard let marker = try? database.addMarker(Marker(meetingId: meetingId, time: time, text: text.trimmingCharacters(in: .whitespacesAndNewlines))) else { return nil }
        let live = LiveMarker(id: marker.id ?? 0, time: marker.time, text: marker.text)
        markers.append(live)
        return live
    }

    public func removeMarker(_ id: Int64) {
        try? database.deleteMarker(id)
        markers.removeAll { $0.id == id }
    }

    public func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.title = trimmed
        try? database.update(meetingId: meetingId) { meeting in
            meeting.title = trimmed
            meeting.titleIsCustom = true
        }
    }

    /// The transcript so far as plain text, for the live summary.
    public func transcriptText() -> String {
        lines.map { "[\(TimeFormat.clock($0.start))] \(displayName(for: $0.speakerKey)): \($0.text)" }.joined(separator: "\n")
    }
}

extension RecordingSession {
    /// The sound for a waveform: the louder track, or for the demo made-up speech that rises and falls with syllables
    /// and short pauses, worked out when it is read (a timer would nap with a demo started in the background).
    public func waveformLevel(microphoneOnly: Bool = false) -> Float {
        guard let since = demoSpeechSince else { return microphoneOnly ? microphoneLevel : max(systemLevel, microphoneLevel) }
        let time = Date().timeIntervalSince(since)
        guard Int(time * 1.6) % 9 != 0 else { return 0.08 }
        let envelope = 0.55 + 0.3 * sin(time * 0.9) * cos(time * 0.33)
        return Float(envelope * Double.random(in: 0.45...1))
    }

    /// For the demo mode's screenshots of the warnings.
    func showMicrophoneProblem(_ problem: MicrophoneProblem?) {
        microphoneProblem = problem
    }

    /// Fills the session with a made-up conversation, for the demo mode's screenshots.
    func loadDemoLines() {
        state = .recording
        elapsed = 754
        microphoneLevel = 0.12
        systemLevel = 0.64
        demoSpeechSince = Date()
        voices = [
            MeetingSpeaker.meKey: LiveVoice(key: MeetingSpeaker.meKey, label: Strings.meLabel, personId: "p-me", name: nil, suggestedName: nil, speech: 40),
            "S1": LiveVoice(key: "S1", label: Strings.speakerLabel(1), personId: "p-anna", name: "Anna Berger", suggestedName: nil, speech: 90),
            "S2": LiveVoice(key: "S2", label: Strings.speakerLabel(2), personId: "p-thomas", name: "Thomas Klein", suggestedName: nil, speech: 70),
            "S3": LiveVoice(key: "S3", label: Strings.speakerLabel(3), personId: "p-jonas", name: "Jonas Weber", suggestedName: nil, speech: 20),
            "S4": LiveVoice(key: "S4", label: Strings.speakerLabel(4), personId: nil, name: nil, suggestedName: "Paula", speech: 6),
        ]
        func line(_ id: String, _ key: String, _ start: Double, _ end: Double, _ text: String) -> LiveLine {
            LiveLine(id: id, speakerKey: key, channel: key == MeetingSpeaker.meKey ? .microphone : .system, start: start, end: end, text: text, isPartial: false)
        }
        let german = AppLanguage.current == .german
        let texts = german ? [
            "Dann zum Sprint-Ziel: Release 2.4 stabil bekommen. Mehr nehmen wir uns diesmal nicht vor.",
            "Dann sollten wir das Import-Ticket rausnehmen. Das ist zu groß für zwei Wochen.",
            "Einverstanden. Ich nehme den PDF-Export, das hängt ja sowieso an mir.",
            "Ich kann bei QA unterstützen, wenn Thomas mir die Testfälle schickt.",
            "Hallo zusammen, sorry für die Verspätung – hier ist Paula aus dem Support.",
            "Willkommen, Paula. Wir sind gerade beim Sprint-Ziel und haben das Import-Ticket …",
            "Budget für Testgeräte klären",
        ] : [
            "Next, the sprint goal: get release 2.4 stable. That's all we're taking on this time.",
            "Then we should drop the import ticket. It's too big for two weeks.",
            "Agreed. I'll take the PDF export, that one's on me anyway.",
            "I can help with QA if Thomas sends me the test cases.",
            "Hi everyone, sorry I'm late – this is Paula from support.",
            "Welcome, Paula. We're on the sprint goal and just took the import ticket …",
            "Sort out the budget for test devices",
        ]
        lines = [
            line("1", "S1", 598, 606, texts[0]),
            line("2", "S2", 621, 628, texts[1]),
            line("3", MeetingSpeaker.meKey, 640, 646, texts[2]),
            line("4", "S3", 675, 681, texts[3]),
            line("5", "S4", 708, 714, texts[4]),
        ]
        partials = [.system: LiveLine(id: "partial-system", speakerKey: "S2", channel: .system, start: 740, end: 740, text: texts[5], isPartial: true)]
        markers = [LiveMarker(id: 1, time: 662, text: texts[6])]
        if UserDefaults.standard.bool(forKey: "demo.talk") { keepTalking(german: german) }
    }

    /// The demo goes on talking (`-demo.talk YES`), a few words at a time as the speech recognition hands them over, to
    /// see the live transcript move.
    private func keepTalking(german: Bool) {
        let sentences = german ? [
            "Genau, das war der Punkt mit dem Import. Dafür bräuchten wir mindestens noch jemanden aus dem Backend, und der ist gerade im Urlaub.",
            "Dann machen wir das im nächsten Sprint. Ich schreibe es auf und kläre vorher mit Miriam, was wirklich gebraucht wird.",
            "Was den PDF-Export angeht: Die Tabellen sind das Problem. Ab ungefähr vierzig Seiten wird das Rendering so langsam, dass der Server abbricht.",
            "Kannst du das bis Mittwoch schaffen?",
            "Ja, Mittwoch passt. Donnerstag könnte Thomas dann schon testen.",
        ] : [
            "Right, that was the point about the import. We'd need at least one more person from the backend team, and they're on vacation right now.",
            "Then we do it next sprint. I'll write it down and check with Miriam what we really need first.",
            "About the PDF export: the tables are the problem. From around forty pages on, rendering gets so slow that the server gives up.",
            "Can you do that by Wednesday?",
            "Yes, Wednesday works. Thomas could start testing on Thursday then.",
        ]
        Task { [weak self] in
            var time = 754.0, index = 0
            self?.handle(.final(channel: .system, start: 740, end: 752, text: self?.partials[.system]?.text ?? "", speaker: nil, embedding: nil, voice: nil))
            while let self, self.state == .recording || self.state == .paused {
                let words = sentences[index % sentences.count].split(separator: " ")
                let channel: Channel = index % 5 == 4 ? .microphone : .system
                let start = time
                var said = 0
                while said < words.count {
                    try? await Task.sleep(for: .seconds(1.5))
                    time += 1.5
                    self.elapsed = time
                    said = min(words.count, said + Int.random(in: 3...6))
                    self.handle(.partial(channel: channel, start: start, text: words.prefix(said).joined(separator: " ")))
                }
                try? await Task.sleep(for: .seconds(0.8))
                self.handle(.final(channel: channel, start: start, end: time, text: words.joined(separator: " "), speaker: nil, embedding: nil, voice: nil))
                try? await Task.sleep(for: .seconds(0.7))
                time += 1.5
                index += 1
            }
        }
    }
}
