import Foundation
import TranscriptsKit

// A command line for the pipeline, for testing it on real audio without the app.
//
//   transcripts-cli models [--model ultra]
//   transcripts-cli transcribe <file>
//   transcripts-cli diarize <file>
//   transcripts-cli live <file> [--channel system|microphone]
//   transcripts-cli record --mic <file> --system <file> [--speed 4] [--root <dir> --meeting <id>] [--no-ahead] [--live-only]
//                          (--live-only: without the pass afterwards, but with how long the call stood there twice)
//   transcripts-cli ahead --mic <file> [--system <file>] [--cuts 600,300]
//                          (a whole recording, played from files; with --meeting, more of a meeting recorded before)
//   transcripts-cli echo --mic <file> --system <file> --out <file.caf> [--live]   (the microphone without the call's echo)
//   transcripts-cli process [--mic <file>] [--system <file>] [--import <file>] [--root <dir>] [--attendees "A, B"] [--title T]
//   transcripts-cli process --root <dir> --meeting <id>   (a meeting of a copy of the app's folder, processed again)
//   transcripts-cli confirm --root <dir> --meeting <id> --assign "S1=Anna Berger, S2=Thomas Klein"
//   transcripts-cli join --root <dir> [--meetings <id,id,…>] [--leave-to-app]   (meetings recorded one after another
//                          made one, as "Zusammenführen" in the app does it, and transcribed again; without --meetings
//                          all of them; with --leave-to-app the app transcribes it when it next starts, as it does
//                          a meeting it was in the middle of: with the user's settings, and summarized if they say so)
//   transcripts-cli summarize --root <dir> --meeting <id> --provider ollama|anthropic|openai|google [--model M] [--url U]
//   transcripts-cli maintain --root <dir>     (the one-time repair and voice update, on a copy of the app's folder:
//                          call tracks, lines fitted to their speech, voices judged again)
//   transcripts-cli voices --root <dir>       (everyone's voice groups and each meeting's speakers)
//   transcripts-cli speech --root <dir> --meeting <id> [--channel system|microphone] [--from s] [--to s]
//                          (where the voice activity detector hears speech in a meeting's track, next to its lines)

struct Arguments {
    var positional: [String] = []
    var options: [String: String] = [:]

    init(_ arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("--") {
                let key = String(argument.dropFirst(2))
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                    options[key] = arguments[index + 1]
                    index += 2
                } else {
                    options[key] = "true"
                    index += 1
                }
            } else {
                positional.append(argument)
                index += 1
            }
        }
    }

    subscript(_ key: String) -> String? { options[key] }
}

/// What the live command collects from the transcriber's callbacks.
final class LiveLog: @unchecked Sendable {
    let lock = NSLock()
    var tracker = LiveSpeakerTracker()
    var finals = 0
}

/// Prints each processing step once.
final class StepPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ""
    private let start = Date()

    func show(_ step: String, _ fraction: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard step != last else { return }
        last = step
        print(String(format: "  … %@ (%d %%, after %.1f s)", step, Int(fraction * 100), Date().timeIntervalSince(start)))
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func environment(_ key: String) -> String {
    guard let value = ProcessInfo.processInfo.environment[key], !value.isEmpty else { fail("\(key) missing") }
    return value
}

func seconds(since start: Date) -> String {
    String(format: "%.2f s", Date().timeIntervalSince(start))
}

/// Everyone's voice groups, and each meeting's speakers with the groups of their lines.
func printVoices(_ database: AppDatabase) {
    guard let samples = try? database.voiceSamples(), let people = try? database.people(), let rows = try? database.meetingRows() else { return }
    let names = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0.name) })
    let library = VoiceLibrary(samples: samples)
    var lineTexts: [Int64: String] = [:]
    for row in rows {
        for segment in (try? database.detail(of: row.meeting.id))?.segments ?? [] { if let id = segment.id { lineTexts[id] = segment.text } }
    }
    print("People:")
    for (personId, profile) in library.profiles.sorted(by: { (names[$0.key] ?? "") < (names[$1.key] ?? "") }) {
        print("  \(names[personId] ?? personId): \(profile.samples.count) lines, \(profile.meetingCount) meetings, \(String(format: "%.0f", profile.speech)) s\(profile.possibleSplit != nil ? " — maybe two people" : "")")
        for group in profile.groups {
            let other = library.rank(group.centroid, excluding: [personId]).first
            let hint = other.map { String(format: " → %@ %.2f", names[$0.personId] ?? "?", $0.similarity) } ?? ""
            let text = group.members.compactMap { index -> String? in
                guard let id = profile.samples[index].segmentId else { return nil }
                return lineTexts[id].map { String($0.prefix(30)) }
            }.prefix(2).joined(separator: " | ")
            print(String(format: "    %@ %3d lines %6.1f s confirmed %6.1f s recognised, %d meetings%@  %@", group.isTrusted ? "voice" : "stray", group.members.count, group.speech, group.recognizedSpeech, group.meetings.count, hint, text))
        }
        if !profile.strays.isEmpty { print("    \(profile.strays.count) single lines fit no voice") }
        if !profile.ignored.isEmpty { print("    \(profile.ignored.count) lines left out") }
    }
    if let moves = try? VoiceRecheck.strayMoves(database: database, library: library, thresholds: .standard), !moves.isEmpty {
        print("Lines the app would move:")
        for move in moves {
            let detail = try? database.detail(of: move.meetingId)
            let ids = Set(move.segmentIds)
            let lines: [Segment] = (detail?.segments ?? []).filter { segment in segment.id.map { ids.contains($0) } ?? false }
            let texts: [String] = lines.map { String($0.text.prefix(40)) }
            print(String(format: "  %@ %@ → %@ (%.2f): %@", detail?.meeting.title ?? "?", move.fromKey, names[move.personId] ?? "?", move.similarity, texts.joined(separator: " | ")))
        }
    }
    for row in rows {
        guard let detail = try? database.detail(of: row.meeting.id), !detail.segments.isEmpty else { continue }
        print("“\(row.meeting.title)”:")
        let groups = SpeakerVoices.groups(of: detail.segments)
        for speaker in detail.speakers.sorted(by: { $0.talkTime > $1.talkTime }) {
            let who = speaker.personId.flatMap { names[$0] } ?? detail.displayName(for: speaker.key)
            print(String(format: "  %@ %@ %@ %.0f s  %@", speaker.key, speaker.assignment.rawValue, who, speaker.talkTime, speaker.suggestionReason ?? ""))
            let all = groups[speaker.key] ?? []
            let shown = Set(SpeakerVoices.notable(all).map(\.id))
            for group in all where group.speech >= 5 {
                let best = library.rank(group.centroid, without: row.meeting.id).prefix(2)
                    .map { "\(names[$0.personId] ?? "?") \(String(format: "%.2f", $0.similarity))" }.joined(separator: ", ")
                let toMain = all.first.map { VoiceMath.cosine($0.centroid, group.centroid) } ?? 1
                let here = library.rank(group.centroid, excludingMeeting: row.meeting.id).prefix(2)
                    .map { "\(names[$0.personId] ?? "?") \(String(format: "%.2f", $0.similarity))" }.joined(separator: ", ")
                print("        with this meeting: \(here)")
                print(String(format: "    %@ group %d: %3d lines %6.1f s  to main %.2f  sounds like %@  „%@“", shown.contains(group.id) ? "*" : " ", group.index + 1, group.segmentIds.count, group.speech, toMain, best, String(group.example.text.prefix(44))))
            }
        }
    }
}

let all = Array(CommandLine.arguments.dropFirst())
guard let command = all.first else { fail("usage: transcripts-cli <models|transcribe|diarize|live|record|process|confirm|summarize> …") }
let args = Arguments(Array(all.dropFirst()))
let model = TranscriptionModel(rawValue: args["model"] ?? "ultra") ?? .ultra
let engine = SpeechEngine.shared

func prepare() async {
    let start = Date()
    let steps = StepPrinter()
    do {
        try await engine.prepare(model: model) { state in
            if case .preparing(let step, let fraction) = state {
                steps.show(step, fraction)
            }
        }
    } catch {
        fail("Preparing the models failed: \(error.localizedDescription)")
    }
    print("Models ready (\(model.title)) in \(seconds(since: start))")
}

switch command {
case "models":
    await prepare()

case "transcribe":
    guard let path = args.positional.first else { fail("transcribe <file>") }
    await prepare()
    var audio = try SpeechAudio.load(URL(fileURLWithPath: path))
    if let from = args["from"].flatMap(Double.init), let to = args["to"].flatMap(Double.init) {
        audio = Array(audio[SpeechAudio.samples(from)..<min(audio.count, SpeechAudio.samples(to))])
    }
    let start = Date()
    let result = try await engine.transcribe(audio)
    print("Transcribed \(String(format: "%.1f", SpeechAudio.seconds(audio.count))) s of audio in \(seconds(since: start))")
    print(result.text)
    print("\(result.words.count) words; first: \(result.words.prefix(5).map { "\($0.text)@\(String(format: "%.2f", $0.start))" })")
    if let range = args["words"]?.split(separator: "-").compactMap({ Double($0) }), range.count == 2 {
        for word in result.words where word.start >= range[0] && word.start <= range[1] {
            print(String(format: "  %7.2f – %7.2f  %@", word.start, word.end, word.text))
        }
    }

case "diarize":
    guard let path = args.positional.first else { fail("diarize <file>") }
    await prepare()
    let audio = try SpeechAudio.load(URL(fileURLWithPath: path))
    let start = Date()
    let result = try await engine.diarize(audio, threshold: args["threshold"].flatMap(Double.init), minSpeakers: args["min"].flatMap(Int.init))
    print("Diarized in \(seconds(since: start)): \(Set(result.turns.map(\.speaker)).count) speakers, \(result.turns.count) turns")
    for turn in result.turns {
        print(String(format: "  %7.2f – %7.2f  %@", turn.start, turn.end, turn.speaker))
    }

case "live":
    guard let path = args.positional.first else { fail("live <file>") }
    await prepare()
    let channel = Channel(rawValue: args["channel"] ?? "system") ?? .system
    let audio = try SpeechAudio.load(URL(fileURLWithPath: path))
    let log = LiveLog()
    let transcriber = LiveTranscriber(channel: channel, engine: engine) { event in
        log.lock.lock()
        defer { log.lock.unlock() }
        switch event {
        case .partial(_, let start, let text):
            print(String(format: "  [partial %6.2f] %@", start, text))
        case .final(_, let start, let end, let text, let speaker, let embedding, _):
            let key = speaker ?? embedding.map { log.tracker.assign($0, duration: end - start) } ?? "?"
            log.finals += 1
            print(String(format: "  [final %6.2f–%6.2f %@] %@", start, end, key, text))
        case .silence:
            break
        }
    }
    let start = Date()
    let chunk = SpeechAudio.samples(0.1)
    var offset = 0
    while offset < audio.count {
        let end = min(offset + chunk, audio.count)
        await transcriber.feed(Array(audio[offset..<end]))
        offset = end
    }
    await transcriber.finish()
    try await Task.sleep(for: .milliseconds(300))
    print("Live pass over \(String(format: "%.1f", SpeechAudio.seconds(audio.count))) s took \(seconds(since: start)); \(log.finals) utterances, \(log.tracker.voices.count) voices")

case "process":
    let root = URL(fileURLWithPath: args["root"] ?? NSTemporaryDirectory() + "transcripts-cli-\(UUID().uuidString.prefix(8))")
    AppPaths.overrideRoot = root
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try AppDatabase.openShared(at: root)
    let meeting: Meeting
    if let id = args["meeting"] {
        // A meeting of a copy of the app's folder, processed again as "Neu verarbeiten" does it.
        guard let existing = try database.detail(of: id)?.meeting else { fail("no such meeting") }
        meeting = existing
    } else {
        let attendees = (args["attendees"] ?? "").split(separator: ",").map { Attendee(name: $0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.name.isEmpty }
        let isImport = args["import"] != nil
        meeting = Meeting(title: args["title"] ?? "Test", status: .processing, origin: isImport ? .importedFile : .recording, attendees: attendees)
        try database.save(meeting)
        let folder = AppPaths.folder(for: meeting.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let mic = args["mic"] { try FileManager.default.copyItem(at: URL(fileURLWithPath: mic), to: AppPaths.rawFile(for: meeting.id, channel: .microphone)) }
        if let system = args["system"] { try FileManager.default.copyItem(at: URL(fileURLWithPath: system), to: AppPaths.rawFile(for: meeting.id, channel: .system)) }
        if let file = args["import"] {
            let url = URL(fileURLWithPath: file)
            try FileManager.default.copyItem(at: url, to: AppPaths.importedFile(for: meeting.id, extension: url.pathExtension))
        }
    }
    await prepare()
    let processor = MeetingProcessor(database: database, engine: engine)
    let start = Date()
    let steps = StepPrinter()
    try await processor.process(meetingId: meeting.id, options: .init(model: model, defaultMyName: args["me"] ?? "Lukas")) { step, fraction in
        steps.show(step, fraction)
    }
    print("Processed in \(seconds(since: start)). Meeting \(meeting.id), root \(root.path)")
    guard let detail = try database.detail(of: meeting.id) else { fail("no detail") }
    print("Language: \(detail.meeting.language ?? "?"), duration \(TimeFormat.duration(detail.meeting.duration))")
    print("Speakers:")
    for speaker in detail.speakers {
        let person = speaker.personId.flatMap { detail.people[$0]?.name } ?? "-"
        let suggestion = speaker.suggestedPersonId.flatMap { detail.people[$0]?.name } ?? speaker.suggestedName ?? "-"
        print("  \(speaker.key) \(speaker.label) · \(speaker.assignment.rawValue) · person \(person) · suggestion \(suggestion) · \(speaker.suggestionReason ?? "") · talk \(String(format: "%.1f", speaker.talkTime)) s")
    }
    print("Transcript:")
    for segment in detail.segments {
        print(String(format: "  [%6.2f] %@: %@", segment.start, detail.displayName(for: segment.speakerKey), segment.text))
    }

case "record":
    // record --mic <file> --system <file> [--speed 4] [--root <dir>] [--no-ahead]: a full recording from files.
    let root = URL(fileURLWithPath: args["root"] ?? NSTemporaryDirectory() + "transcripts-record-\(UUID().uuidString.prefix(8))")
    AppPaths.overrideRoot = root
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try AppDatabase.openShared(at: root)
    await prepare()
    let speed = args["speed"].flatMap(Double.init) ?? 4
    var files: [Channel: FileAudioSource] = [:]
    if let mic = args["mic"] { files[.microphone] = try FileAudioSource(url: URL(fileURLWithPath: mic), speed: speed) }
    if let system = args["system"] { files[.system] = try FileAudioSource(url: URL(fileURLWithPath: system), speed: speed) }
    let length = files.values.map(\.duration).max() ?? 0
    // Stop like a person would: once everything was played, plus a moment of silence.
    let finished = AsyncStream<Void> { continuation in
        for source in files.values { source.onFinished = { continuation.yield() } }
    }
    // More of a meeting recorded before, as "Weiter aufnehmen" in the app does it.
    let previous = try args["meeting"].map { id in
        try database.update(meetingId: id) { $0.status = .recording }
        guard let detail = try database.detail(of: id) else { fail("no such meeting") }
        return detail
    }
    let meeting = previous?.meeting ?? Meeting(title: "Aufnahme aus Dateien", status: .recording)
    if previous == nil { try database.save(meeting) }
    let session = RecordingSession(meeting: meeting, database: database, configuration: .init(), sources: files, continuing: previous)
    try await session.start()
    let started = Date()
    // --no-ahead: the pass afterwards does it all.
    if args["no-ahead"] != nil { session.follower?.stop() }
    print("Recording \(String(format: "%.1f", length)) s at \(speed)× …\(previous == nil ? "" : String(format: " after %.1f s recorded before", session.offset))")
    // How long the user's side showed what the call was saying (its echo out of the speakers), in seconds of the recording.
    let echoes = Task { @MainActor in
        var shown = 0.0, twice = 0.0, last = Date(), text = ""
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
            let passed = Date().timeIntervalSince(last) * speed
            last = Date()
            guard let mine = session.partials[.microphone] else { continue }
            shown += passed
            let theirs = session.lines.filter { $0.channel == .system && $0.end > mine.start - 1.5 }.map(\.text) + [session.partials[.system]?.text ?? ""]
            let isTwice = LiveLineCheck.repeats(mine.text, of: theirs)
            if isTwice { twice += passed }
            if mine.text != text {
                text = mine.text
                if args["live-only"] != nil { print(String(format: "  spoken [%6.2f] %@%@", mine.start, isTwice ? "TWICE " : "", text)) }
            }
        }
        return (shown: shown, twice: twice)
    }
    // How long after they were said the live lines appear, in seconds of the recording.
    let delays = Task { @MainActor in
        var seen = Set(session.lines.map(\.id))
        var delays: [Double] = []
        while !Task.isCancelled {
            let now = Date().timeIntervalSince(started) * speed
            for line in session.lines where seen.insert(line.id).inserted { delays.append(now - (line.end - session.offset)) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return delays.sorted()
    }
    var done = 0
    for await _ in finished {
        done += 1
        if done == files.count { break }
    }
    try await Task.sleep(for: .seconds(1))
    delays.cancel()
    let sorted = await delays.value
    if !sorted.isEmpty {
        print(String(format: "Live lines appeared %.2f s after they were said (median), %.2f s (9 of 10), %.2f s (latest)", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last!))
    }
    await session.stop()
    let lines = session.lines
    let voices = session.voices
    echoes.cancel()
    let echo = await echoes.value
    print(String(format: "Of the user's lines while being spoken, %.1f s on screen, %.1f s said what the call said", echo.shown, echo.twice))
    print("Stopped after \(seconds(since: started)); live lines: \(lines.count), voices: \(voices.count)")
    print("Microphone problem: \(session.microphoneProblem.map { "\($0)" } ?? "none"), call audio blocked: \(session.systemAudioSeemsBlocked)")
    for line in lines {
        print(String(format: "  live [%6.2f] %@: %@", line.start, session.displayName(for: line.speakerKey), line.text))
    }
    for voice in voices.values.sorted(by: { $0.key < $1.key }) {
        print("  live voice \(voice.key): \(voice.name ?? voice.label)\(voice.suggestedName.map { " (vielleicht \($0))" } ?? ""), \(Int(voice.speech)) s")
    }
    if args["live-only"] != nil { exit(0) }
    let processor = MeetingProcessor(database: database, engine: engine)
    let stopped = Date()
    let prepared = args["no-ahead"] == nil ? await session.follower?.finish() : nil
    print("Waited \(seconds(since: stopped)) for the work ahead")
    let steps = StepPrinter()
    try await processor.process(meetingId: meeting.id, options: .init(model: model, defaultMyName: "Lukas"), prepared: prepared) { step, fraction in
        steps.show(step, fraction)
    }
    print("Pass done \(seconds(since: stopped)) after the recording")
    guard let detail = try database.detail(of: meeting.id) else { fail("no detail") }
    print("Final: \(detail.segments.count) lines, \(detail.speakers.count) voices, duration \(String(format: "%.1f", detail.meeting.duration)) s, status \(detail.meeting.status.rawValue)")
    for segment in detail.segments {
        print(String(format: "  final [%6.2f] %@: %@", segment.start, detail.displayName(for: segment.speakerKey), segment.text))
    }
    // Like the app: keep the recording compressed, then make sure it can still be processed again.
    try AudioArchiver.compress(meetingId: meeting.id)
    let folder = AppPaths.folder(for: meeting.id)
    let stored = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in stored.sorted() {
        let url = folder.appendingPathComponent(name)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0
        print(String(format: "File %@: %.1f s, %d KB", name, SpeechAudio.duration(of: url), size / 1024))
    }
    try await processor.process(meetingId: meeting.id, options: .init(model: model, defaultMyName: "Lukas"))
    guard let again = try database.detail(of: meeting.id) else { fail("no detail") }
    let same = again.segments.map(\.text) == detail.segments.map(\.text)
    print("Processed again from the compressed files: \(again.segments.count) lines, \(again.speakers.count) voices, same text: \(same)")

case "echo":
    // echo --mic <file> --system <file> --out <file> [--live]: the microphone without the call's echo, as the pass hears
    // it, or with --live as the live transcript does.
    guard let mic = args["mic"], let system = args["system"], let out = args["out"] else { fail("echo --mic <file> --system <file> --out <file>") }
    let microphone = try SpeechAudio.load(URL(fileURLWithPath: mic)), call = try SpeechAudio.load(URL(fileURLWithPath: system))
    let start = Date()
    let cleaned = args["live"] != nil ? EchoSuppressor.cleanLive(microphone: microphone, call: call) : EchoSuppressor.clean(microphone: microphone, reference: call) ?? microphone
    print("Cleaned \(String(format: "%.1f", SpeechAudio.seconds(cleaned.count))) s in \(seconds(since: start))")
    let writer = try AudioFileWriter(url: URL(fileURLWithPath: out), encoding: .float)
    try writer.write(cleaned)
    writer.close()

case "ahead":
    // ahead --mic <file> [--system <file>] [--cuts 600,300]: whether the pass gives the same with what was worked out
    // ahead as without, for the whole recording and cut back to each of these lengths (the longest first).
    let root = URL(fileURLWithPath: args["root"] ?? NSTemporaryDirectory() + "transcripts-ahead-\(UUID().uuidString.prefix(8))")
    AppPaths.overrideRoot = root
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try AppDatabase.openShared(at: root)
    let meeting = Meeting(title: "Test", status: .processing)
    try database.save(meeting)
    var channels: [Channel] = []
    for channel in Channel.allCases {
        guard let file = args[channel == .microphone ? "mic" : "system"] else { continue }
        let writer = try AudioFileWriter(url: AppPaths.rawFile(for: meeting.id, channel: channel))
        try writer.write(try SpeechAudio.load(URL(fileURLWithPath: file)))
        writer.close()
        channels.append(channel)
    }
    await prepare()
    let start = Date()
    let follower = RecordingFollower(meetingId: meeting.id, channels: channels, database: database, engine: engine, thresholds: .standard, pause: 0)
    while !follower.hasCaughtUp { try await Task.sleep(for: .milliseconds(100)) }
    let prepared = await follower.finish()
    print("Worked ahead in \(seconds(since: start))")
    let processor = MeetingProcessor(database: database, engine: engine)
    func pass(_ prepared: PreparedRecording?) async throws -> (result: String, took: String) {
        // From scratch: nothing carried over from the pass before.
        try database.replaceTranscript(meetingId: meeting.id, segments: [], speakers: [])
        let start = Date()
        try await processor.process(meetingId: meeting.id, options: .init(model: model, defaultMyName: "Lukas"), prepared: prepared)
        guard let detail = try database.detail(of: meeting.id) else { fail("no detail") }
        let lines = detail.segments.map { "\($0.speakerKey) \($0.channel) \($0.start) \($0.end) \($0.text) \($0.embedding?.hashValue ?? 0)" }
        let voices = detail.speakers.map { "\($0.key) \($0.assignment) \($0.talkTime) \($0.embedding?.hashValue ?? 0)" }
        return ((lines + voices).joined(separator: "\n"), seconds(since: start))
    }
    var different = 0
    for cut in [nil] + (args["cuts"] ?? "").split(separator: ",").map({ Double($0) }) {
        if let cut {
            for channel in channels { try AudioFileWriter.cut(AppPaths.rawFile(for: meeting.id, channel: channel), to: cut) }
        }
        let ahead = try await pass(prepared)
        let whole = try await pass(nil)
        let same = ahead.result == whole.result
        if !same { different += 1 }
        print("\(cut.map { "Cut to \($0) s" } ?? "Whole recording"): \(ahead.took) instead of \(whole.took), \(whole.result.split(separator: "\n").count) lines and voices, \(same ? "the same" : "DIFFERENT")")
        if !same, args["show"] != nil {
            for (a, b) in zip(ahead.result.split(separator: "\n"), whole.result.split(separator: "\n")) where a != b { print("  ahead \(a)\n  whole \(b)") }
        }
    }
    if different > 0 { fail("\(different) results differ") }

case "join":
    guard let rootPath = args["root"] else { fail("join --root <dir> [--meetings <id,id,…>]") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    let database = try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath))
    let chosen = args["meetings"].map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) }
    let meetings = try database.meetingRows().map(\.meeting).filter { chosen?.contains($0.id) ?? true }.sorted { $0.startedAt < $1.startedAt }
    guard meetings.count > 1 else { fail("join needs two meetings or more") }
    func show(_ detail: MeetingDetail, _ prefix: String) {
        for segment in detail.segments {
            let name = segment.speakerKey == MeetingSpeaker.meKey ? "Du" : detail.textName(for: segment.speakerKey)
            print(String(format: "  %@ [%6.2f] %@ (%@): %@", prefix, segment.start, name, detail.speaker(for: segment.speakerKey)?.assignment.rawValue ?? "-", segment.text))
        }
    }
    for meeting in meetings {
        guard let detail = try database.detail(of: meeting.id) else { continue }
        print("Before: “\(meeting.title)” \(meeting.id), \(String(format: "%.1f", meeting.duration)) s, \(detail.segments.count) lines, \(detail.markers.count) markers")
        show(detail, "before")
    }
    let parts = try MeetingJoin.join(meetings.map(\.id), database: database, step: "Wartet")
    for part in parts { print(String(format: "Joined %@ from %.1f s", part.meetingId, part.offset)) }
    if args["leave-to-app"] != nil {
        print("Left to the app: “\(meetings[0].title)” \(meetings[0].id) waits for its pass")
        exit(0)
    }
    await prepare()
    let processor = MeetingProcessor(database: database, engine: engine)
    let steps = StepPrinter()
    try await processor.process(meetingId: meetings[0].id, options: .init(model: model, defaultMyName: args["me"] ?? "Lukas")) { step, fraction in
        steps.show(step, fraction)
    }
    guard let detail = try database.detail(of: meetings[0].id) else { fail("no detail") }
    print("After: \(try database.meetingRows().count) meeting(s); “\(detail.meeting.title)” \(String(format: "%.1f", detail.meeting.duration)) s, \(detail.segments.count) lines, \(detail.markers.count) markers, status \(detail.meeting.status.rawValue)")
    for speaker in detail.speakers {
        print("  \(speaker.key) \(speaker.label) · \(speaker.assignment.rawValue) · \(speaker.personId.flatMap { detail.people[$0]?.name } ?? "-") · \(String(format: "%.1f", speaker.talkTime)) s")
    }
    show(detail, "after")

case "confirm":
    // confirm --root <dir> --meeting <id> --assign "S1=Anna Berger, S2=Thomas Klein"
    guard let rootPath = args["root"], let meetingId = args["meeting"], let pairs = args["assign"] else { fail("confirm --root --meeting --assign") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    let database = try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath))
    guard let detail = try database.detail(of: meetingId) else { fail("no such meeting") }
    for pair in pairs.split(separator: ",") {
        let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let speaker = detail.speaker(for: parts[0]) else { continue }
        let person = try database.person(named: parts[1])
        try database.assign(speaker, to: person.id)
        print("  \(parts[0]) → \(person.name)")
    }
    print("Voiceprints: \(try database.voiceprints().count)")

case "summarize":
    guard let rootPath = args["root"], let meetingId = args["meeting"] else { fail("summarize --root <dir> --meeting <id> --provider <p>") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    let database = try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath))
    guard let detail = try database.detail(of: meetingId) else { fail("no such meeting") }
    let providerKind = ProviderKind(rawValue: args["provider"] ?? "ollama") ?? .ollama
    let provider: LLMProvider
    switch providerKind {
    case .ollama: provider = OllamaProvider(baseURL: URL(string: args["url"] ?? "http://localhost:11434")!)
    case .anthropic: provider = AnthropicProvider(apiKey: environment("ANTHROPIC_API_KEY"))
    case .openAI: provider = OpenAIProvider(apiKey: environment("OPENAI_API_KEY"))
    case .google: provider = GeminiProvider(apiKey: environment("GEMINI_API_KEY"))
    }
    let models = try await provider.models()
    guard let chosen = args["model"] ?? models.first?.id else { fail("no models") }
    print("Models: \(models.prefix(8).map(\.id)) → using \(chosen)")
    let start = Date()
    let outcome = try await Summarizer.summarize(detail, myName: args["me"] ?? "Lukas", provider: provider, model: chosen)
    print("Summarized in \(seconds(since: start))")
    print("Title: \(outcome.title)")
    print("Overview: \(outcome.overview)")
    print("Decisions: \(outcome.decisions)")
    print("Action items: \(outcome.actionItems.map { "\($0.text) [\($0.owner ?? "-"), \($0.due ?? "-")]" })")
    print("Open questions: \(outcome.openQuestions)")
    print("Speaker names: \(outcome.speakerNames.map { "\($0.speakerLabel) → \($0.name) (\($0.evidence))" })")

case "mic":
    // mic [--seconds 10] [--device <uid>]: what the app's microphone capture delivers, second by second, without
    // keeping any of it. Exact zeros mean the Mac hands out silence; see MicrophoneCapture.
    let capture = MicrophoneCapture()
    capture.deviceUID = args["device"]
    let lock = NSLock()
    var count = 0, zeros = 0, sum: Double = 0
    capture.onSamples = { samples in
        lock.withLock {
            count += samples.count
            zeros += samples.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
            sum += samples.reduce(0) { $0 + Double($1 * $1) }
        }
    }
    try capture.start()
    for second in 1...(args["seconds"].flatMap(Int.init) ?? 10) {
        try await Task.sleep(for: .seconds(1))
        let line = lock.withLock {
            let rms = count > 0 ? (sum / Double(count)).squareRoot() : 0
            defer { count = 0; zeros = 0; sum = 0 }
            return String(format: "%3d s: %6d samples, %5.1f %% exact zeros, %6.1f dBFS", second, count, count > 0 ? Double(zeros) / Double(count) * 100 : 0, 20 * log10(max(rms, 1e-9)))
        }
        print(line)
    }
    capture.stop()

case "maintain":
    // maintain --root <dir>: what the app does once after this update, on a copy of its folder: repairs call
    // tracks recorded at the wrong rate (and processes those meetings again), fits every meeting's lines to their
    // speech and takes their voices again from it, and judges every unsettled voice again.
    guard let rootPath = args["root"] else { fail("maintain --root <dir>") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    let database = try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath))
    await prepare()
    let processor = MeetingProcessor(database: database, engine: engine)
    for row in try database.meetingRows() where row.meeting.origin == .recording {
        if try CallTrackRepair.repairFile(meetingId: row.meeting.id) {
            print("Repaired the call track of “\(row.meeting.title)”; processing it again …")
            let start = Date()
            try await processor.process(meetingId: row.meeting.id, options: .init(model: model, defaultMyName: args["me"] ?? "Lukas"))
            print("  done in \(seconds(since: start))")
        }
    }
    // As after the update that fitted lines to their speech: every meeting once.
    for row in try database.meetingRows() where row.meeting.status == .ready && AudioArchiver.hasAudio(meetingId: row.meeting.id) {
        let start = Date()
        try await processor.fitLines(meetingId: row.meeting.id, model: model)
        print("Lines fitted to their speech in “\(row.meeting.title)” (\(seconds(since: start)))")
    }
    var library = VoiceLibrary(samples: try database.voiceSamples())
    for _ in 0..<2 {
        let renamed = try VoiceRecheck.run(database: database, library: library, thresholds: .standard)
        if renamed > 0 { library = VoiceLibrary(samples: try database.voiceSamples()) }
        let joined = try VoiceRecheck.joinFragments(database: database, library: library, thresholds: .standard)
        if joined > 0 { library = VoiceLibrary(samples: try database.voiceSamples()) }
        let moved = try VoiceRecheck.moveStrayLines(database: database, library: library, thresholds: .standard)
        if moved > 0 { library = VoiceLibrary(samples: try database.voiceSamples()) }
        print("Voices judged again: \(renamed) changed, \(joined) fragments joined, \(moved) groups of lines moved")
        if renamed == 0, joined == 0, moved == 0 { break }
    }
    printVoices(database)

case "speech":
    // speech --root <dir> --meeting <id> [--channel system|microphone] [--from s] [--to s]: where the voice activity
    // detector hears speech in a meeting's track, next to its lines.
    guard let rootPath = args["root"], let meetingId = args["meeting"] else { fail("speech --root <dir> --meeting <id>") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    let database = try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath))
    let channel = Channel(rawValue: args["channel"] ?? "system") ?? .system
    guard let url = AppPaths.playbackAudio(for: meetingId, channel: channel) else { fail("no audio") }
    let samples = try SpeechAudio.load(url)
    let from = Double(args["from"] ?? "0") ?? 0
    let to = Double(args["to"] ?? "") ?? SpeechAudio.seconds(samples.count)
    await prepare()
    let regions = try await engine.speechRegions(in: samples)
    print("Speech:")
    for region in regions where region.upperBound > from && region.lowerBound < to {
        let slice = samples[SpeechAudio.samples(region.lowerBound)..<min(samples.count, SpeechAudio.samples(region.upperBound))]
        print(String(format: "  %8.2f – %8.2f  %5.2f s  %6.1f dB", region.lowerBound, region.upperBound, region.upperBound - region.lowerBound, 20 * log10(max(SpeechAudio.rms(slice), 1e-7))))
    }
    print("Lines:")
    for line in (try database.detail(of: meetingId))?.segments ?? [] where line.channel == channel && line.end > from && line.start < to {
        print(String(format: "  %8.2f – %8.2f  %@  %@", line.start, line.end, line.speakerKey, String(line.text.prefix(60))))
    }

case "voices":
    // voices --root <dir>: everyone's voice groups, and each meeting's speakers with the groups of their lines.
    guard let rootPath = args["root"] else { fail("voices --root <dir>") }
    AppPaths.overrideRoot = URL(fileURLWithPath: rootPath)
    printVoices(try AppDatabase.openShared(at: URL(fileURLWithPath: rootPath)))

default:
    fail("unknown command \(command)")
}
