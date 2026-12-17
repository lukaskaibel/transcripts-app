import AVFoundation
import FluidAudio
import Foundation
import NaturalLanguage

/// The full pass over a finished recording: transcribe both channels with the large model, separate
/// the voices, name them, and save the result. Replaces the live transcript.
public final class MeetingProcessor: @unchecked Sendable {
    public struct Options: Sendable {
        public var model: TranscriptionModel
        public var thresholds: VoiceThresholds
        /// Let voices the app recognised by itself refine what it knows about people. (Confirmed voices
        /// always count.)
        public var learnVoices: Bool
        /// The name used for the user before they set one.
        public var defaultMyName: String

        public init(model: TranscriptionModel = .ultra, thresholds: VoiceThresholds = .standard, learnVoices: Bool = true, defaultMyName: String = String(localized: "Ich", comment: "the user's name until they set one")) {
            self.model = model
            self.thresholds = thresholds
            self.learnVoices = learnVoices
            self.defaultMyName = defaultMyName
        }
    }

    public typealias Progress = @Sendable (_ step: String, _ fraction: Double) -> Void

    let database: AppDatabase
    let engine: SpeechEngine

    public init(database: AppDatabase, engine: SpeechEngine = .shared) {
        self.database = database
        self.engine = engine
    }

    /// A meeting that is recorded again while it is processed (see `AppModel.resumeRecording`) stays as the recording
    /// leaves it: the pass writes nothing more to it and ends with `CancellationError`. `prepared` is what is known of
    /// the recording already; the result is the same without, it only takes longer.
    public func process(meetingId: String, options: Options, prepared: PreparedRecording? = nil, progress: Progress? = nil) async throws {
        let report: Progress = { [database] step, fraction in
            try? database.update(meetingId: meetingId) { meeting in
                guard meeting.status == .processing else { return }
                meeting.processingStep = step
                meeting.progress = fraction
            }
            progress?(step, fraction)
        }
        try database.update(meetingId: meetingId) { meeting in
            guard meeting.status != .recording else { return }
            meeting.status = .processing
            meeting.errorMessage = nil
        }
        do {
            try await run(meetingId: meetingId, options: options, prepared: prepared, report: report)
        } catch {
            try? database.update(meetingId: meetingId) { meeting in
                guard meeting.status == .processing, !(error is CancellationError) else { return }
                meeting.status = .failed
                meeting.errorMessage = error.localizedDescription
                meeting.processingStep = nil
            }
            throw error
        }
    }

    private func run(meetingId: String, options: Options, prepared: PreparedRecording?, report: @escaping Progress) async throws {
        report(String(localized: "Modelle werden geladen"), 0.01)
        try await engine.prepare(model: options.model) { state in
            if case .preparing(let step, let fraction) = state {
                report(String(localized: "\(step) wird geladen", comment: "processing step; the argument names the model being loaded: Spracherkennung, Stimmerkennung or Sprechertrennung"), 0.01 + fraction * 0.04)
            }
        }
        guard let meeting = try await database.reader.read({ try Meeting.fetchOne($0, key: meetingId) }) else { return }
        guard meeting.status == .processing else { throw CancellationError() }

        report(String(localized: "Audio wird gelesen"), 0.06)
        let importURL = AppPaths.existingImport(for: meetingId)
        var microphone = try AppPaths.existingAudio(for: meetingId, channel: .microphone).map(SpeechAudio.load) ?? []
        let system = try AppPaths.existingAudio(for: meetingId, channel: .system).map(SpeechAudio.load) ?? []
        let imported = try importURL.map(SpeechAudio.load) ?? []
        let duration = SpeechAudio.seconds(max(microphone.count, system.count, imported.count))
        try Task.checkCancellation()

        let people = try database.people()
        let me = try database.mePerson(defaultName: options.defaultMyName)
        // Everyone's voice, but nothing of this meeting itself: what was said about it before comes back
        // through the confirmed names below, not by recognising the meeting in itself.
        let library = VoiceLibrary(samples: try database.voiceSamples().filter {
            $0.meetingId != meetingId && (options.learnVoices || $0.source != .automatic)
        })

        // What the models already made of the tracks, as far as it is the same audio.
        prepared?.use(options.model)
        let preparedTracks = prepared?.tracks ?? [:]
        let context = Context(library: library, people: people, me: me.id, thresholds: options.thresholds)
        var tracks: [Channel: Track] = [:]
        var echoLevels: EchoLevels?
        // The microphone without the echo is written while the models work.
        var withoutEcho: [Float]?

        if !imported.isEmpty {
            tracks[.microphone] = try await track(imported, known: nil)
        } else {
            report(String(localized: "Sprache wird gesucht"), 0.08)
            let call = try await track(system, known: preparedTracks[.system])
            if call.speechSeconds >= Self.minimumCallSpeech, !microphone.isEmpty {
                // Played through speakers, the call comes back into the microphone: a second, later copy of
                // every voice in the recording and in the user's own lines.
                report(String(localized: "Echo wird entfernt"), 0.09)
                if let cleaned = EchoSuppressor.clean(microphone: microphone, reference: system) {
                    echoLevels = EchoLevels(raw: MicrophoneWords.levels(microphone), cleaned: MicrophoneWords.levels(cleaned), call: MicrophoneWords.levels(system))
                    microphone = cleaned
                    withoutEcho = cleaned
                    try Task.checkCancellation()
                }
            }
            tracks[.system] = call
            tracks[.microphone] = try await track(microphone, known: preparedTracks[.microphone])
        }
        if withoutEcho == nil {
            // Nothing to take out: no version without the echo, and none left over from a shorter recording of this
            // meeting (recorded further since).
            try? FileManager.default.removeItem(at: AppPaths.cleanedMicrophoneFile(for: meetingId))
        }
        let toSave = withoutEcho
        async let echoSaved: Void? = toSave.flatMap { try? Self.saveCleanedMicrophone($0, meetingId: meetingId) }
        let draft = try await transcript(of: tracks, echo: echoLevels, isImport: !imported.isEmpty, context: context, report: report)
        _ = await echoSaved
        try Task.checkCancellation()
        var lines = draft.lines
        let lineEmbeddings = draft.embeddings
        let isRoom = lines.allSatisfy { $0.channel == .microphone }

        // Confirmed names from before (live, or an earlier pass over this meeting) stay with the same speech.
        // Read only now: the user may have named someone in the minutes this pass took.
        let carried = Self.carriedOver(from: try database.detail(of: meetingId), to: &lines)
        let embeddings = Self.speakerVoices(lines, lineEmbeddings: lineEmbeddings)
        var voiceOf = embeddings
        var talk: [String: Double] = [:]
        var samples: [String: (Double, Double)] = [:]
        for (key, indices) in Dictionary(grouping: lines.indices, by: { lines[$0].speakerKey }) {
            talk[key] = indices.reduce(0) { $0 + lines[$1].duration }
            if let longest = indices.max(by: { lines[$0].duration < lines[$1].duration }) {
                samples[key] = (lines[longest].start, min(lines[longest].end, lines[longest].start + 12))
            }
        }

        // In a room recording, one of the voices may be the user's.
        var userFoundByVoice = false
        if isRoom, !lines.contains(where: { $0.speakerKey == MeetingSpeaker.meKey }),
           let key = Self.roomVoiceOfUser(embeddings.filter { carried.assignments[$0.key] == nil }, library: library, me: me.id, threshold: options.thresholds.automatic) {
            for index in lines.indices where lines[index].speakerKey == key {
                lines[index].speakerKey = MeetingSpeaker.meKey
            }
            voiceOf[MeetingSpeaker.meKey] = voiceOf.removeValue(forKey: key)
            talk[MeetingSpeaker.meKey] = talk.removeValue(forKey: key)
            samples[MeetingSpeaker.meKey] = samples.removeValue(forKey: key)
            userFoundByVoice = true
        }

        // Name the voices.
        let remoteKeys = Self.orderedKeys(lines).filter { $0 != MeetingSpeaker.meKey }
        let labels = Dictionary(uniqueKeysWithValues: remoteKeys.enumerated().map { ($1, Strings.speakerLabel($0 + 1)) })
        let voices = remoteKeys.filter { carried.assignments[$0] == nil }.map { VoiceToName(key: $0, embedding: voiceOf[$0], talkTime: talk[$0] ?? 0) }
        let finder = NameEvidenceFinder(knownNames: people.map(\.name) + meeting.attendees.map(\.personName))
        let spoken = lines.map { SpokenLine(speakerKey: $0.speakerKey, text: $0.text) }
        let guesses = NameEvidenceFinder.guesses(from: finder.clues(in: spoken))
        let peopleById = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })

        var identifier = SpeakerIdentifier(library: library, people: people, attendees: meeting.attendees, thresholds: options.thresholds) { key in
            key == MeetingSpeaker.meKey ? me.firstName : (labels[key] ?? key)
        }
        var decisions = identifier.decide(voices: voices, guesses: guesses)
        // Second pass: quotes can now name the people that were recognised in the first.
        var known = decisions.compactMapValues { $0.personId.flatMap { peopleById[$0]?.firstName } }
        for (key, personId) in carried.assignments { known[key] = personId.flatMap { peopleById[$0]?.firstName } }
        identifier.nameOfKey = { key in
            if key == MeetingSpeaker.meKey { return me.firstName }
            return known[key] ?? labels[key] ?? key
        }
        decisions = identifier.decide(voices: voices, guesses: guesses)

        report(String(localized: "Wird gespeichert"), 0.93)
        var speakers: [MeetingSpeaker] = []
        if lines.contains(where: { $0.speakerKey == MeetingSpeaker.meKey }) {
            speakers.append(MeetingSpeaker(
                meetingId: meetingId, key: MeetingSpeaker.meKey, label: Strings.meLabel, personId: me.id,
                assignment: userFoundByVoice ? .automatic : .confirmed,
                confidence: 1, talkTime: talk[MeetingSpeaker.meKey] ?? 0, embedding: voiceOf[MeetingSpeaker.meKey]?.embeddingData,
                sampleStart: samples[MeetingSpeaker.meKey]?.0, sampleEnd: samples[MeetingSpeaker.meKey]?.1, channel: .microphone
            ))
        }
        for key in remoteKeys {
            var speaker = MeetingSpeaker(
                meetingId: meetingId, key: key, label: labels[key] ?? key, talkTime: talk[key] ?? 0, embedding: voiceOf[key]?.embeddingData,
                sampleStart: samples[key]?.0, sampleEnd: samples[key]?.1,
                channel: lines.first { $0.speakerKey == key }?.channel ?? .system
            )
            speaker.rejectedPersonIds = carried.rejections[key] ?? []
            if let carriedPerson = carried.assignments[key] {
                speaker.personId = carriedPerson
                speaker.assignment = .confirmed
                speaker.confidence = 1
            } else if let decision = decisions[key], [decision.personId, decision.suggestedPersonId].compactMap({ $0 }).contains(where: speaker.rejectedPersonIds.contains) {
                // Whom the user ruled out is not proposed again.
                speaker.assignment = .unknown
            } else {
                let decision = decisions[key] ?? .unknown
                speaker.personId = decision.personId
                speaker.assignment = decision.assignment
                speaker.suggestedPersonId = decision.suggestedPersonId
                speaker.suggestedName = decision.suggestedName
                speaker.suggestionReason = decision.reason
                speaker.confidence = decision.confidence
                speaker.candidatePersonIds = decision.candidates.filter { !speaker.rejectedPersonIds.contains($0) }
            }
            speakers.append(speaker)
        }
        let segments = lines.indices.map { index in
            let line = lines[index]
            return Segment(
                meetingId: meetingId, speakerKey: line.speakerKey, channel: line.channel, start: line.start, end: line.end, text: line.text,
                embedding: lineEmbeddings[index]?.embeddingData, voiceIgnored: carried.ignoredLines.contains(index)
            )
        }
        let text = lines.map(\.text).joined(separator: " ")
        let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        try Task.checkCancellation()
        let saved = try database.replaceProcessedTranscript(meetingId: meetingId, segments: segments, speakers: speakers) { meeting in
            meeting.status = .ready
            meeting.progress = 1
            meeting.processingStep = nil
            meeting.duration = max(meeting.duration, duration)
            meeting.language = language
            meeting.transcriptionModel = options.model.title
        }
        // Recorded further while this pass ran: the pass after that recording counts.
        guard saved else { throw CancellationError() }
        report(String(localized: "Fertig", comment: "processing step: everything is done"), 1)
    }

    /// At most this many lines get a voice embedding, those with the most speech.
    static let maximumEmbeddedLines = 800
    /// And a line needs this much speech for one.
    static let minimumEmbeddedSpeech = 1.0

    /// `lines` fitted to the speech of their channel (see `LineSpeech`): each ends where its speech ends, not where the
    /// speech model stretched its last word to, and those with the most speech get a voice embedding (by index) of that
    /// speech only. `voice` makes the embedding of stretches of a channel's audio.
    static func fitted(
        _ lines: [DraftLine], audio: [Channel: any AudioSampleSource], speech: [Channel: [ClosedRange<Double>]],
        progress: ((Double) -> Void)? = nil, voice: (Channel, [Range<Int>]) async throws -> [Float]?
    ) async throws -> (lines: [DraftLine], embeddings: [Int: [Float]]) {
        var lines = lines
        var parts: [[ClosedRange<Double>]] = []
        for index in lines.indices {
            let channel = lines[index].channel
            let fitted = LineSpeech.fitted(lines[index], to: speech[channel] ?? [], audio: audio[channel])
            lines[index] = fitted.line
            parts.append(fitted.parts)
        }
        let seconds = parts.map(LineSpeech.seconds)
        let measured = seconds.indices.filter { seconds[$0] >= minimumEmbeddedSpeech }
            .sorted { seconds[$0] > seconds[$1] }
            .prefix(maximumEmbeddedLines)
        var embeddings: [Int: [Float]] = [:]
        for (count, index) in measured.enumerated() {
            let channel = lines[index].channel
            guard let samples = audio[channel]?.sampleCount else { continue }
            embeddings[index] = try await voice(channel, LineSpeech.ranges(of: parts[index], count: samples))
            if count % 20 == 0 {
                try Task.checkCancellation()
                progress?(Double(count) / Double(measured.count))
            }
        }
        return (lines, embeddings)
    }

    /// Fits the lines of a meeting to the audio that is still there, as processing does it now (see `LineSpeech`): each
    /// line ends where its speech ends, and its voice embedding is taken from that speech only. For meetings processed
    /// before lines had voices of their own, or before lines were fitted to their speech. The words stay as they are.
    public func fitLines(meetingId: String, model: TranscriptionModel) async throws {
        guard let detail = try database.detail(of: meetingId) else { return }
        try await engine.prepare(model: model)
        var samples: [Channel: [Float]] = [:]
        if let imported = AppPaths.existingImport(for: meetingId) {
            samples[.microphone] = try SpeechAudio.load(imported)
        } else {
            for channel in Channel.allCases {
                if let url = AppPaths.playbackAudio(for: meetingId, channel: channel) { samples[channel] = try SpeechAudio.load(url) }
            }
        }
        var speech: [Channel: [ClosedRange<Double>]] = [:]
        for (channel, samples) in samples { speech[channel] = try await self.speech(samples) }
        let audio = samples.mapValues { ArrayAudioSampleSource(samples: $0) }
        // Lines on a channel whose audio is gone stay as they are. Saved lines have no word times; where they end is
        // judged by how loud their speech is (see `LineSpeech.quieterThanLine`).
        let lines = detail.segments.filter { $0.id != nil && audio[$0.channel] != nil }
        guard !lines.isEmpty else { return }
        let drafts = lines.map { DraftLine(speakerKey: $0.speakerKey, channel: $0.channel, start: $0.start, end: $0.end, words: []) }
        let fitted = try await Self.fitted(drafts, audio: audio, speech: speech) { [engine] channel, ranges in
            try await engine.voiceEmbedding(ranges.flatMap { samples[channel]![$0] }[...])
        }
        try database.saveFittedLines(lines.indices.map { index in
            AppDatabase.FittedLine(line: lines[index], end: fitted.lines[index].end, embedding: fitted.embeddings[index])
        }, meetingId: meetingId)
    }

    // MARK: From audio to lines

    /// Less speech than this in the call, and everyone is in the room.
    static let minimumCallSpeech = 3.0
    /// Less speech than this on the microphone isn't worth transcribing.
    static let minimumSpeech = 0.5

    /// One track of a meeting: its audio, where it has speech, and what the models already made of it.
    struct Track {
        var audio: any AudioSampleSource
        var speech: [ClosedRange<Double>]
        var known: KnownTrack

        var speechSeconds: Double { LineSpeech.seconds(speech) }
    }

    /// Loudness of the microphone before and after the echo came out, and of the call, to tell the user's words from
    /// what is left of the echo (see `MicrophoneWords`).
    struct EchoLevels {
        var raw: [Float] = []
        var cleaned: [Float] = []
        var call: [Float] = []
    }

    /// Whom the app knows, for telling voices apart.
    struct Context {
        var library: VoiceLibrary
        var people: [Person]
        var me: String?
        var thresholds: VoiceThresholds
    }

    /// The context of a meeting that is still being recorded.
    func context(for meetingId: String, thresholds: VoiceThresholds) throws -> Context {
        let people = try database.people()
        return Context(library: VoiceLibrary(samples: try database.voiceSamples().filter { $0.meetingId != meetingId }),
                       people: people, me: people.first(where: \.isMe)?.id, thresholds: thresholds)
    }

    private func track(_ samples: [Float], known: KnownTrack?) async throws -> Track {
        let known = known ?? KnownTrack()
        known.keep(for: samples)
        return Track(audio: ArrayAudioSampleSource(samples: samples), speech: try await speech(samples, known: known.speech), known: known)
    }

    /// The lines of a meeting with their voices: everything of the pass that only needs the audio. `RecordingFollower`
    /// runs it too, over a recording so far, so that most of what the models are asked here is known by the end.
    /// `ahead`: the meeting is still being recorded.
    func transcript(of tracks: [Channel: Track], echo: EchoLevels?, isImport: Bool, context: Context, ahead: Bool = false, report: @escaping Progress) async throws -> (lines: [DraftLine], embeddings: [Int: [Float]]) {
        var lines: [DraftLine] = []
        if isImport, let microphone = tracks[.microphone] {
            lines = try await room(microphone, meStart: 0.1, context: context, ahead: ahead, report: report)
        } else if let system = tracks[.system], system.speechSeconds >= Self.minimumCallSpeech {
            report(String(localized: "Gesprächspartner werden transkribiert"), 0.12)
            let systemText = try await engine.transcribe(system.audio, with: system.known.words, ahead: ahead)
            try Task.checkCancellation()
            report(String(localized: "Stimmen werden getrennt"), 0.4)
            let diarization = try await engine.diarize(system.audio, with: system.known.turns) { fraction in report(String(localized: "Stimmen werden getrennt"), 0.4 + fraction * 0.25) }
            let turns = try await refined(diarization.turns, words: systemText.words, track: system, context: context, excluding: context.me.map { [$0] } ?? [], ahead: ahead)
            let speakers = TranscriptAssembly.speakers(for: systemText.words, turns: turns)
            let breaks = TranscriptAssembly.pauseBreaks(words: systemText.words, turns: turns)
            let systemLines = TranscriptAssembly.renumbered(TranscriptAssembly.lines(words: systemText.words, speakers: speakers, channel: .system, breaks: breaks)).lines
            var microphoneLines: [DraftLine] = []
            try Task.checkCancellation()
            if let microphone = tracks[.microphone], microphone.speechSeconds >= Self.minimumSpeech {
                report(String(localized: "Deine Spur wird transkribiert"), 0.67)
                var words = try await engine.transcribe(microphone.audio, with: microphone.known.words, ahead: ahead).words
                if let echo {
                    // Leaving out the echo's words also splits the user's lines where the call talked.
                    words = MicrophoneWords.own(words, cleaned: echo.cleaned, raw: echo.raw, call: echo.call)
                }
                let all = TranscriptAssembly.lines(
                    words: words,
                    speakers: words.map { _ in MeetingSpeaker.meKey },
                    channel: .microphone
                )
                microphoneLines = TranscriptAssembly.removeEchoes(microphone: all, system: systemLines)
            }
            lines = TranscriptAssembly.merged(systemLines, microphoneLines)
        } else if let microphone = tracks[.microphone], microphone.speechSeconds >= Self.minimumSpeech {
            // No call audio: a meeting in the room, everyone on the microphone.
            lines = try await room(microphone, meStart: 0.12, context: context, ahead: ahead, report: report)
        }

        try Task.checkCancellation()
        report(String(localized: "Stimmen werden erkannt"), 0.8)
        // A voice embedding for every line with enough speech to have one: the app learns voices line by line, and
        // a line that sounds like someone else than the rest of its speaker stands out.
        return try await Self.fitted(lines, audio: tracks.mapValues(\.audio), speech: tracks.mapValues(\.speech)) { fraction in
            report(String(localized: "Stimmen werden erkannt"), 0.8 + 0.1 * fraction)
        } voice: { channel, ranges in try await voice(in: ranges, of: tracks[channel]!, ahead: ahead) }
    }

    /// The voice in stretches of a track.
    private func voice(in ranges: [Range<Int>], of track: Track, ahead: Bool) async throws -> [Float]? {
        if let known = track.known.voice(in: ranges) { return known }
        let start = ContinuousClock.now
        let voice = try await engine.voiceEmbedding(ranges.flatMap { try track.audio.samples(in: $0) }[...])
        track.known.keep(voice, in: ranges)
        // Beside a recording, there is no hurry, and the live transcript needs the models too.
        if ahead { try await Task.sleep(for: ContinuousClock.now - start) }
        return voice
    }

    /// A recording with everyone on one channel: transcribe, separate the voices, number them.
    private func room(_ track: Track, meStart: Double, context: Context, ahead: Bool, report: @escaping Progress) async throws -> [DraftLine] {
        report(String(localized: "Wird transkribiert"), meStart)
        let text = try await engine.transcribe(track.audio, with: track.known.words, ahead: ahead)
        report(String(localized: "Stimmen werden getrennt"), 0.45)
        let diarization = try await engine.diarize(track.audio, with: track.known.turns) { fraction in report(String(localized: "Stimmen werden getrennt"), 0.45 + fraction * 0.3) }
        let turns = try await refined(diarization.turns, words: text.words, track: track, context: context, excluding: [], ahead: ahead)
        let speakers = TranscriptAssembly.speakers(for: text.words, turns: turns)
        let breaks = TranscriptAssembly.pauseBreaks(words: text.words, turns: turns)
        return TranscriptAssembly.renumbered(TranscriptAssembly.lines(words: text.words, speakers: speakers, channel: .microphone, breaks: breaks)).lines
    }

    /// Checks the diarizer's turns against the voice library and splits voices that turn out to be
    /// several known people (see `VoiceRefinement`).
    private func refined(_ turns: [SpeakerTurn], words: [TimedWord], track: Track, context: Context, excluding: Set<String>, ahead: Bool) async throws -> [SpeakerTurn] {
        guard !context.library.isEmpty, !turns.isEmpty else { return turns }
        let finder = NameEvidenceFinder(knownNames: context.people.map(\.name))
        var units: [VoiceRefinement.Unit] = []
        for turn in turns {
            var embedding: [Float]?
            if turn.end - turn.start >= 1.0 {
                embedding = try await voice(in: [Self.range(of: track.audio.sampleCount, from: turn.start, to: min(turn.end, turn.start + 30))], of: track, ahead: ahead)
            }
            let text = TranscriptAssembly.join(words.filter { ($0.start + $0.end) / 2 >= turn.start && ($0.start + $0.end) / 2 < turn.end })
            units.append(VoiceRefinement.Unit(key: turn.speaker, duration: turn.end - turn.start, embedding: embedding, introducedNames: finder.introducedNames(in: text)))
        }
        let names = Dictionary(uniqueKeysWithValues: context.people.map { ($0.id, $0.name) })
        let keys = VoiceRefinement.refine(units, library: context.library, thresholds: context.thresholds, excluding: excluding) { names[$0] }
        return zip(turns, keys).map { turn, key in SpeakerTurn(speaker: key, start: turn.start, end: turn.end) }
    }

    /// Where a track has speech.
    private func speech(_ audio: [Float], known: SpeechProbabilities = SpeechProbabilities()) async throws -> [ClosedRange<Double>] {
        guard audio.count >= SpeechAudio.samples(0.5) else { return [] }
        // Silence from a tap without permission or an empty call is exactly zero; skip the model then.
        if SpeechAudio.rms(audio) < 1e-5 { return [] }
        return try await engine.speechRegions(in: audio, with: known)
    }

    /// What the user settled about a meeting before it was processed (again): confirmed names and lines
    /// left out of a voice, matched to the new transcript by time.
    struct CarriedOver {
        /// Speaker key → the person confirmed for that speech; nil inside: confirmed as nobody to name.
        var assignments: [String: String?] = [:]
        /// Speaker key → people the user said that speech is not.
        var rejections: [String: [String]] = [:]
        /// Indices of lines the user had left out of their speaker's voice.
        var ignoredLines: Set<Int> = []
    }

    /// Carries confirmed names over from the meeting's previous transcript (the live one, or an earlier
    /// pass): a new voice whose speech is mostly what a confirmed speaker said before is that person. Two
    /// new voices that were one confirmed speaker become one again.
    static func carriedOver(from previous: MeetingDetail?, to lines: inout [DraftLine]) -> CarriedOver {
        guard let previous else { return CarriedOver() }
        let nobody = ""
        var stretches: [String: [(Double, Double)]] = [:]
        let confirmed = Dictionary(uniqueKeysWithValues: previous.speakers.filter { $0.assignment == .confirmed }.map { ($0.key, $0) })
        for segment in previous.segments {
            // The microphone is you anyway; lines of yours that came through the call are carried over like any name.
            guard let speaker = confirmed[segment.speakerKey], !speaker.isMe || (segment.channel == .system && speaker.personId != nil) else { continue }
            stretches[speaker.personId ?? nobody, default: []].append((segment.start, segment.end))
        }
        let ignored = previous.segments.filter(\.voiceIgnored).map { ($0.start, $0.end) }
        func overlap(_ start: Double, _ end: Double, _ ranges: [(Double, Double)]) -> Double {
            ranges.reduce(0) { $0 + max(0, min(end, $1.1) - max(start, $1.0)) }
        }

        var result = CarriedOver()

        // A voice the user took out of their own microphone track (someone in the room, the call through the
        // speakers) and named stays out of it.
        let separated = previous.speakers.filter { $0.assignment == .confirmed && !$0.isMe && $0.channel == .microphone }
        if !separated.isEmpty {
            var used = Set(lines.map(\.speakerKey))
            var keyFor: [String: String] = [:]
            for index in lines.indices where lines[index].speakerKey == MeetingSpeaker.meKey {
                let best = separated.map { speaker in
                    (speaker, overlap(lines[index].start, lines[index].end, previous.segments.filter { $0.speakerKey == speaker.key }.map { ($0.start, $0.end) }))
                }.max { $0.1 < $1.1 }
                guard let best, best.1 >= lines[index].duration * 0.5 else { continue }
                if keyFor[best.0.key] == nil {
                    var key = best.0.key
                    var number = 1
                    while used.contains(key) { key = "S\(number)"; number += 1 }
                    used.insert(key)
                    keyFor[best.0.key] = key
                }
                lines[index].speakerKey = keyFor[best.0.key]!
            }
        }

        var keyOfPerson: [String: String] = [:]
        let talk = Dictionary(grouping: lines, by: \.speakerKey).mapValues { $0.reduce(0) { $0 + $1.duration } }
        let keys = orderedKeys(lines).filter { $0 != MeetingSpeaker.meKey }.sorted { (talk[$0] ?? 0) > (talk[$1] ?? 0) }
        for key in keys where !stretches.isEmpty {
            let own = lines.filter { $0.speakerKey == key }
            let spoken = talk[key] ?? 0
            let best = stretches.map { person, ranges in (person, own.reduce(0) { $0 + overlap($1.start, $1.end, ranges) }) }
                .max { $0.1 < $1.1 }
            guard let best, best.1 >= max(2, spoken * 0.5) else { continue }
            if best.0 != nobody, let target = keyOfPerson[best.0] {
                for index in lines.indices where lines[index].speakerKey == key { lines[index].speakerKey = target }
            } else {
                keyOfPerson[best.0] = key
                result.assignments[key] = .some(best.0 == nobody ? nil : best.0)
            }
        }
        if !ignored.isEmpty {
            for index in lines.indices where overlap(lines[index].start, lines[index].end, ignored) >= lines[index].duration * 0.5 {
                result.ignoredLines.insert(index)
            }
        }
        // "That's not them" sticks to the speech too.
        let rejecting = previous.speakers.filter { !$0.rejectedPersonIds.isEmpty }
        if !rejecting.isEmpty {
            let talkNow = Dictionary(grouping: lines, by: \.speakerKey).mapValues { $0.reduce(0) { $0 + $1.duration } }
            for (key, own) in Dictionary(grouping: lines, by: \.speakerKey) where key != MeetingSpeaker.meKey {
                for speaker in rejecting {
                    let ranges = previous.segments.filter { $0.speakerKey == speaker.key }.map { ($0.start, $0.end) }
                    let shared = own.reduce(0) { $0 + overlap($1.start, $1.end, ranges) }
                    if shared >= max(2, (talkNow[key] ?? 0) * 0.5) {
                        result.rejections[key, default: []] += speaker.rejectedPersonIds.filter { !(result.rejections[key] ?? []).contains($0) }
                    }
                }
            }
        }
        return result
    }

    /// Each speaker's voice: the centroid of their biggest group of lines, so a few lines of someone else
    /// (crosstalk, an echo) don't blur it.
    static func speakerVoices(_ lines: [DraftLine], lineEmbeddings: [Int: [Float]]) -> [String: [Float]] {
        var result: [String: [Float]] = [:]
        for (key, indices) in Dictionary(grouping: lines.indices, by: { lines[$0].speakerKey }) {
            let voiced = indices.filter { lineEmbeddings[$0] != nil }
            guard !voiced.isEmpty else { continue }
            let vectors = voiced.map { lineEmbeddings[$0]! }
            let durations = voiced.map { lines[$0].duration }
            guard let main = VoiceClustering.groups(vectors, durations: durations).groups.first else { continue }
            result[key] = VoiceClustering.centroid(of: main, in: vectors, weights: durations.map { Float(min(max($0, 0.5), 20)) })
        }
        return result
    }

    /// Keeps the microphone track without the call's echo, for playback.
    static func saveCleanedMicrophone(_ samples: [Float], meetingId: String) throws {
        // In place only once it is whole, and not at all when the pass is stopped meanwhile (the meeting is recorded
        // further then).
        let file = AppPaths.cleanedMicrophoneFile(for: meetingId)
        let unfinished = file.deletingLastPathComponent().appendingPathComponent("unfinished-" + file.lastPathComponent)
        let writer = try AudioFileWriter(url: unfinished, encoding: .aac)
        defer {
            writer.close()
            try? FileManager.default.removeItem(at: unfinished)
        }
        var offset = 0
        let chunk = SpeechAudio.samples(30)
        while offset < samples.count {
            try Task.checkCancellation()
            let end = min(offset + chunk, samples.count)
            try writer.write(Array(samples[offset..<end]))
            offset = end
        }
        writer.close()
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: unfinished, to: file)
    }

    /// The voice closest to the user's own, if it is close enough and doesn't sound even more like
    /// someone else the app knows.
    static func roomVoiceOfUser(_ embeddings: [String: [Float]], library: VoiceLibrary, me: String, threshold: Float) -> String? {
        embeddings.compactMap { key, embedding -> (key: String, similarity: Float)? in
            guard let best = library.rank(embedding).first, best.personId == me, best.similarity >= threshold else { return nil }
            return (key, best.similarity)
        }
        .max { $0.similarity < $1.similarity }?
        .key
    }

    /// The samples from `start` to `end` seconds in a track of `count` samples.
    static func range(of count: Int, from start: Double, to end: Double) -> Range<Int> {
        let lower = max(0, min(count, SpeechAudio.samples(start)))
        let upper = max(lower, min(count, SpeechAudio.samples(end)))
        return lower..<upper
    }

    static func orderedKeys(_ lines: [DraftLine]) -> [String] {
        var seen: [String] = []
        for line in lines where !seen.contains(line.speakerKey) { seen.append(line.speakerKey) }
        return seen
    }
}

/// Shrinks a processed recording: the uncompressed recording files become compressed ones.
public enum AudioArchiver {
    public static func compress(meetingId: String) throws {
        for channel in Channel.allCases {
            let raw = AppPaths.rawFile(for: meetingId, channel: channel)
            guard FileManager.default.fileExists(atPath: raw.path) else { continue }
            let target = AppPaths.audioFile(for: meetingId, channel: channel)
            let samples = try SpeechAudio.load(raw)
            let writer = try AudioFileWriter(url: target, encoding: .aac)
            var offset = 0
            let chunk = SpeechAudio.samples(30)
            while offset < samples.count {
                let end = min(offset + chunk, samples.count)
                try writer.write(Array(samples[offset..<end]))
                offset = end
            }
            writer.close()
            // Only drop the original once the compressed file reads back with the same length.
            let written = SpeechAudio.duration(of: target)
            if abs(written - SpeechAudio.seconds(samples.count)) < 1.0 {
                try FileManager.default.removeItem(at: raw)
            }
        }
    }

    /// Deletes a meeting's audio entirely (the transcript stays).
    public static func deleteAudio(meetingId: String) {
        for channel in Channel.allCases {
            try? FileManager.default.removeItem(at: AppPaths.rawFile(for: meetingId, channel: channel))
            try? FileManager.default.removeItem(at: AppPaths.audioFile(for: meetingId, channel: channel))
        }
        try? FileManager.default.removeItem(at: AppPaths.cleanedMicrophoneFile(for: meetingId))
        for ext in ["m4a", "caf"] { try? FileManager.default.removeItem(at: AppPaths.originalSystemFile(for: meetingId, extension: ext)) }
    }

    public static func hasAudio(meetingId: String) -> Bool {
        Channel.allCases.contains { AppPaths.existingAudio(for: meetingId, channel: $0) != nil } || AppPaths.existingImport(for: meetingId) != nil
    }
}
