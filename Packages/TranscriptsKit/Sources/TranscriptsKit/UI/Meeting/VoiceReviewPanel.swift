import SwiftUI

/// What the app isn't sure about in one speaker's lines.
struct SpeakerDoubts: Equatable {
    /// A group of the speaker's lines that sounds like someone else.
    struct Voice: Equatable, Identifiable {
        /// "Stimme 2": the speaker's own voice is the first.
        var number: Int
        var group: SpeakerVoices.Group
        /// Its lines still in question, in order.
        var lines: [Segment]
        var id: String { group.id }
    }

    /// The speaker's own voice, to compare with.
    var main: SpeakerVoices.Group?
    var voices: [Voice] = []
    /// Lines the app moved to the speaker because they sound like them.
    var moved: [Segment] = []

    var isEmpty: Bool { voices.isEmpty && moved.isEmpty }
}

/// Asks who says the lines the app isn't sure about, in the panel where voices are named: the voice plays, the lines
/// stand in bold among those around them, and Yes or Someone Else settles it. Played, they come one after another from
/// the speaker's own channel only, cut to where the voice is; the line heard stays in view.
struct VoiceReviewPanel: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let speaker: MeetingSpeaker
    let doubts: SpeakerDoubts
    /// Leads back to everyone who spoke, where it was opened from there.
    var back: (() -> Void)?
    var close: () -> Void

    /// Lines answered here: hidden at once, before the speaker's voices are worked out again.
    @State private var answered: Set<Int64> = []
    @State private var skipped: Set<String> = []
    /// Where in each line its voice is.
    @State private var spans: [Int64: ClosedRange<Double>] = [:]
    @State private var startedPlayback = false
    /// The lines someone else is being picked for.
    @State private var picking: Doubt?
    @State private var linesHeight: CGFloat = 120
    @FocusState private var focused: Bool

    /// One set of lines in question.
    fileprivate struct Doubt: Identifiable {
        enum Kind { case voice(SpeakerDoubts.Voice), moved }
        var id: String
        var kind: Kind
        var lines: [Segment]
        var ids: [Int64] { lines.compactMap(\.id) }
    }

    private var open: [Doubt] {
        var result: [Doubt] = doubts.voices.compactMap { voice in
            let lines = voice.lines.filter { !answered.contains($0.id ?? -1) }
            return lines.isEmpty ? nil : Doubt(id: voice.id, kind: .voice(voice), lines: lines)
        }
        let moved = doubts.moved.filter { !answered.contains($0.id ?? -1) }
        if !moved.isEmpty { result.append(Doubt(id: "moved", kind: .moved, lines: moved)) }
        return result.filter { !skipped.contains($0.id) }
    }

    var body: some View {
        let open = open
        Group {
            if let picking {
                picker(picking)
            } else if let current = open.first {
                question(current, canSkip: open.count > 1)
            } else {
                done
            }
        }
        .focusable(picking == nil)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) {
            guard picking == nil, let current = self.open.first else { return .ignored }
            toggle(current)
            return .handled
        }
        .modifier(FlowPanel(isLarge: picking != nil, width: 400))
        .onAppear { focused = true }
        .task(id: doubts.voices.flatMap(\.lines).compactMap(\.id) + doubts.moved.compactMap(\.id)) { await measure() }
        .onDisappear {
            if startedPlayback { model.player.stop() }
        }
    }

    // MARK: The question

    private func question(_ doubt: Doubt, canSkip: Bool) -> some View {
        let wording = wording(of: doubt)
        let line = doubt.lines[resumeIndex(in: doubt)]
        return VStack(alignment: .leading, spacing: 14) {
            FlowHeader(title: String(localized: "\(doubt.lines.count) Zeilen bei \(detail.settledName(for: speaker.key))", comment: "plural: title over lines of a meeting the app isn't sure about; the second argument is the speaker they are with"),
                       isQuiet: true, back: back, skip: canSkip ? { skip(doubt) } : nil, close: close)
            SampleBox(meetingId: detail.meeting.id, channel: line.channel, range: span(of: line), quotes: [], isPlaying: playingLine(in: doubt) != nil) { toggle(doubt) }
            lyrics(doubt)
            HStack(spacing: 12) {
                Avatar(kind: wording.avatar, size: Platform.isMobile ? 48 : 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(wording.question)
                        .font(Platform.isMobile ? .title3.bold() : .system(size: 18, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    LinkedSentence(text: [wording.why, compare].compactMap { $0 }.joined(separator: " "), links: [compare.map { SentenceLink(text: $0, id: "review.compare") }].compactMap { $0 }) { _, _ in
                        if let main = doubts.main { play([main.example], from: 0, limit: 12) }
                    }
                    .font(Platform.isMobile ? .subheadline : .small)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    AnswerButton(title: wording.no.title, id: "review.no") { wording.no.action() }
                    AnswerButton(title: wording.yes.title, id: "review.yes", isMain: true) { wording.yes.action() }
                        .keyboardShortcut(.defaultAction)
                }
                if wording.offersOthers {
                    Button { picking = doubt } label: {
                        Text("Jemand anderes", comment: "naming a voice: it is not the person the app guessed")
                            .font(Platform.isMobile ? .callout : .system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: Platform.isMobile ? 40 : 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainPressStyle())
                    .accessibilityIdentifier("review.other")
                    .debugFrame("review.other")
                }
            }
        }
    }

    private struct Wording {
        var question: String
        var avatar: Avatar.Kind
        /// Why it is asked.
        var why: String
        var no: (title: String, action: () -> Void)
        var yes: (title: String, action: () -> Void)
        /// The first button says something else than "Someone else", which then stands below.
        var offersOthers = true
    }

    /// What is asked about the lines, and what the two answers do.
    private func wording(of doubt: Doubt) -> Wording {
        let ids = doubt.ids
        let name = shortName(of: speaker.key)
        let keep = { answer(ids) { model.keepLines(ids) } }
        let other = (title: String(localized: "Jemand anderes", comment: "naming a voice: it is not the person the app guessed"), action: { picking = doubt })
        let yes: (title: String, action: () -> Void) = (
            speaker.isMe ? String(localized: "Ja, das bin ich", comment: "voice review: the lines are the user's")
                : speaker.personId == nil ? String(localized: "Ja, gehört dazu", comment: "voice review: the lines belong to the voice without a name they are with")
                : String(localized: "Ja, das ist \(name)", comment: "naming a voice: confirm the person the app guessed"), keep
        )
        var why: String
        let before = origins(of: doubt.lines).map { detail.settledName(for: $0) }
        switch doubt.kind {
        case .voice(let voice):
            why = speaker.isMe
                ? String(localized: "Kam über dein Mikrofon, klingt aber nicht wie du.", comment: "voice review: one or more lines on the user's microphone that sound like someone else")
                : String(localized: "Steht bei \(name), klingt aber anders.", comment: "voice review: one or more lines with a speaker that sound unlike them")
            if !before.isEmpty { why += " " + String(localized: "Vorher bei \(before.joined(separator: ", ")).", comment: "voice review: the speakers the moved lines were with before") }
            if let match = match(for: voice), match.id != speaker.personId {
                return Wording(
                    question: match.isMe ? String(localized: "Sprichst du hier?", comment: "voice review: the lines sound like the user") : String(localized: "Ist das \(match.name)?", comment: "naming a voice: whom the app thinks it is"),
                    avatar: match.isMe ? .me(name: match.name) : .person(name: match.name), why: why,
                    no: (speaker.isMe ? String(localized: "Nein, ich", comment: "voice review: the lines are the user's, not the other person's") : String(localized: "Nein, \(name)", comment: "voice review: the lines stay with this person"), keep),
                    yes: (match.isMe ? String(localized: "Ja, das bin ich", comment: "voice review: the lines are the user's") : String(localized: "Ja, das ist \(match.firstName)", comment: "naming a voice: confirm the person the app guessed"),
                          { answer(ids) { model.assignLines(ids, in: detail.meeting.id, to: match.id) } })
                )
            }
        case .moved:
            // The app moves lines to a voice it only guesses at too: then they sound like whom it guesses.
            let soundsLike = speaker.personId == nil ? detail.guesses(for: speaker).first?.name ?? name : name
            why = String(localized: "Die App hat das hierher verschoben, weil es nach \(soundsLike) klingt.", comment: "voice review: one or more lines the app moved to this speaker")
            if let first = before.first {
                why += " " + String(localized: "Vorher bei \(before.joined(separator: ", ")).", comment: "voice review: the speakers the moved lines were with before")
                return Wording(
                    question: question(isMoved: true, name: name), avatar: detail.avatarKind(for: speaker.key), why: why,
                    no: (before.count == 1 ? String(localized: "Zurück zu \(first)", comment: "voice review: help for sending moved lines back") : String(localized: "Zurück", comment: "voice review: send moved lines back to the several speakers they came from"),
                         { answer(ids) { model.returnMovedLines(ids, in: detail.meeting.id) } }),
                    yes: yes
                )
            }
        }
        return Wording(question: question(isMoved: false, name: name), avatar: detail.avatarKind(for: speaker.key), why: why, no: other, yes: yes, offersOthers: false)
    }

    private func question(isMoved: Bool, name: String) -> String {
        if speaker.isMe { return String(localized: "Sprichst du hier?", comment: "voice review: the lines sound like the user") }
        if speaker.personId == nil { return String(localized: "Gehört das zu \(name)?", comment: "voice review: whether lines belong to the voice without a name they are with") }
        return isMoved ? String(localized: "Ist das \(name)?", comment: "naming a voice: whom the app thinks it is") : String(localized: "Ist das wirklich \(name)?", comment: "voice review: whether lines are the person's they are with")
    }

    private func shortName(of key: String) -> String {
        detail.speaker(for: key)?.personId.flatMap { detail.people[$0]?.firstName } ?? detail.settledName(for: key)
    }

    /// The link that plays the speaker's own voice to compare with.
    private var compare: String? {
        guard doubts.main != nil, hasAudio else { return nil }
        return speaker.isMe ? String(localized: "So klingst du", comment: "voice review: play the user's own voice to compare")
            : String(localized: "So klingt \(shortName(of: speaker.key))", comment: "voice review: play the speaker's own voice to compare")
    }

    private func picker(_ doubt: Doubt) -> some View {
        let ids = doubt.ids
        var extras = [PersonPicker.Extra(title: String(localized: "Als eigene Stimme abtrennen"), systemImage: "scissors") {
            answer(ids) { model.separateLines(ids, in: detail.meeting.id) }
        }]
        if case .voice = doubt.kind {
            extras.append(PersonPicker.Extra(title: String(localized: "Nicht für die Stimme verwenden"), systemImage: "nosign") {
                answer(ids) { model.setLinesIgnored(ids, ignored: true) }
            })
        }
        return PersonPicker(
            choices: model.choices(for: nil, in: detail), excluded: speaker.isMe ? model.me?.id : speaker.personId, back: { picking = nil }, close: close,
            choose: { choice in answer(ids) { model.assignLines(ids, in: detail.meeting.id, to: choice) } }, extras: extras
        )
    }

    private var done: some View {
        FlowDone(title: String(localized: "Alles zugeordnet", comment: "voice review: nothing left in question"),
                 message: String(localized: "Die App merkt sich, wer was gesagt hat.", comment: "voice review: after everything is answered"), close: back ?? close)
    }

    // MARK: The lines

    fileprivate struct Row: Identifiable {
        enum Kind {
            /// A line around the ones in question, by whoever said it; `before` the one in question or after it.
            case context(Segment, before: Bool)
            case line(Segment, index: Int)
            /// Time passes between two stretches.
            case gap
        }

        var id: String
        var kind: Kind
    }

    /// The lines in question in transcript order, each with the lines just before and after it, unless the
    /// conversation had moved on by then.
    private func rows(for doubt: Doubt) -> [Row] {
        let all = detail.segments
        let inQuestion = Set(doubt.ids)
        var shown = IndexSet()
        for index in all.indices where all[index].id.map(inQuestion.contains) == true {
            shown.insert(index)
            if index > 0, all[index].start - all[index - 1].end < 30 { shown.insert(index - 1) }
            if index + 1 < all.count, all[index + 1].start - all[index].end < 30 { shown.insert(index + 1) }
        }
        var rows: [Row] = []
        var previous: Int?
        for index in shown {
            if let previous, index > previous + 1 { rows.append(Row(id: "gap-\(index)", kind: .gap)) }
            let line = all[index]
            if let id = line.id, inQuestion.contains(id), let number = doubt.lines.firstIndex(where: { $0.id == id }) {
                rows.append(Row(id: "line-\(id)", kind: .line(line, index: number)))
            } else {
                let before = index + 1 < all.count && all[index + 1].id.map(inQuestion.contains) == true
                rows.append(Row(id: "context-\(line.id ?? Int64(index))", kind: .context(line, before: before)))
            }
            previous = index
        }
        return rows
    }

    private func lyrics(_ doubt: Doubt) -> some View {
        let playing = playingLine(in: doubt)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows(for: doubt)) { row in
                        switch row.kind {
                        case .context(let line, let before):
                            contextRow(line, before: before)
                        case .line(let line, let index):
                            LyricLine(line: line, look: playing == nil ? .still : (playing == line.id ? .playing : .dimmed), canPlay: hasAudio, play: { play(doubt.lines, from: index) }) {
                                lineMenu(line, in: doubt)
                            }
                            .id(row.id)
                        case .gap:
                            Text(verbatim: "⋯").foregroundStyle(Theme.textTertiary).padding(.vertical, 3).accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { linesHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // A fixed height: the panel takes its size from its contents, and a list that can scroll has none of its own.
            .frame(height: min(linesHeight, Platform.isMobile ? 280 : 230))
            .onChange(of: playing) { _, id in
                guard let id else { return }
                withAnimation(.smooth(duration: 0.5)) { proxy.scrollTo("line-\(id)", anchor: UnitPoint(x: 0, y: 0.35)) }
            }
        }
    }

    private func contextRow(_ line: Segment, before: Bool) -> some View {
        var text = AttributedString(shortName(of: line.speakerKey))
        text.font = (Platform.isMobile ? Font.subheadline : .system(size: 13)).weight(.semibold)
        text += AttributedString("  " + line.text)
        return Text(text)
            .font(Platform.isMobile ? .subheadline : .system(size: 13))
            .lineLimit(2)
            .truncationMode(before ? .head : .tail)
            .foregroundStyle(Theme.textTertiary)
            .padding(.vertical, 4)
    }

    /// What can be said about one line on its own.
    @ViewBuilder
    private func lineMenu(_ line: Segment, in doubt: Doubt) -> some View {
        if let id = line.id {
            Button(String(localized: "Nur diese Zeile zuordnen …", comment: "voice review: give one line to someone; opens the list of people"), systemImage: "person") {
                picking = Doubt(id: "line-\(id)", kind: doubt.kind, lines: [line])
            }
            Button(String(localized: "Gehört zu \(detail.settledName(for: speaker.key))", comment: "voice review: this line belongs with the speaker it is with"), systemImage: "checkmark") {
                answer([id]) { model.keepLines([id]) }
            }
            if case .voice = doubt.kind {
                Button("Nicht für die Stimme verwenden", systemImage: "nosign") {
                    answer([id]) { model.setLinesIgnored([id], ignored: true) }
                }
            }
        }
    }

    // MARK: Doing

    private func answer(_ ids: [Int64], _ action: () -> Void) {
        if startedPlayback { model.player.pause() }
        answered.formUnion(ids)
        picking = nil
        action()
    }

    private func skip(_ doubt: Doubt) {
        if startedPlayback { model.player.pause() }
        skipped.insert(doubt.id)
    }

    private func toggle(_ doubt: Doubt) {
        if playingLine(in: doubt) != nil { model.player.pause() } else { play(doubt.lines, from: resumeIndex(in: doubt)) }
    }

    /// Plays the lines from `index` on, one after another, each where its voice is, from its own channel only.
    private func play(_ lines: [Segment], from index: Int, limit: Double? = nil) {
        guard lines.indices.contains(index) else { return }
        var stretches: [ClosedRange<Double>] = []
        for line in lines[index...].sorted(by: { $0.start < $1.start }) {
            var span = span(of: line)
            if let limit, span.upperBound - span.lowerBound > limit { span = span.lowerBound...span.lowerBound + limit }
            if let last = stretches.last, span.lowerBound <= last.upperBound {
                stretches[stretches.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                stretches.append(span)
            }
        }
        let channels = Set(lines.map(\.channel))
        startedPlayback = true
        Task { await model.player.play(meetingId: detail.meeting.id, stretches: stretches, only: channels.count == 1 ? channels.first : nil) }
    }

    /// The line of the doubt the player is in, while it plays.
    private func playingLine(in doubt: Doubt) -> Int64? {
        let player = model.player
        guard player.isPlaying, player.meetingId == detail.meeting.id else { return nil }
        return line(at: player.currentTime, in: doubt)
    }

    private func line(at time: Double, in doubt: Doubt) -> Int64? {
        doubt.lines.first { line in
            let span = span(of: line)
            return time >= span.lowerBound - 0.05 && time < span.upperBound + 0.05
        }?.id
    }

    /// Where a paused playback of the doubt carries on: the line it stopped in, or the first.
    private func resumeIndex(in doubt: Doubt) -> Int {
        guard startedPlayback, model.player.meetingId == detail.meeting.id,
              let id = line(at: model.player.currentTime, in: doubt) else { return 0 }
        return doubt.lines.firstIndex { $0.id == id } ?? 0
    }

    /// Where the voices of the lines in question are in their audio, worked out in the background.
    private func measure() async {
        let meetingId = detail.meeting.id
        let lines = doubts.voices.flatMap(\.lines) + doubts.moved + [doubts.main?.example].compactMap { $0 }
        let measured = await Task.detached(priority: .userInitiated) {
            var result: [Int64: ClosedRange<Double>] = [:]
            for line in lines {
                guard let id = line.id,
                      let file = AppPaths.playbackAudio(for: meetingId, channel: line.channel) ?? AppPaths.existingImport(for: meetingId) else { continue }
                result[id] = AudibleSpan.of(line.start...line.end, in: file)
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        spans = measured
    }

    // MARK: Facts

    private var hasAudio: Bool { AudioArchiver.hasAudio(meetingId: detail.meeting.id) }

    private func span(of line: Segment) -> ClosedRange<Double> {
        line.id.flatMap { spans[$0] } ?? line.start...max(line.end, line.start)
    }

    /// Whom a group of lines sounds like, leaving out what this meeting taught the app.
    private func match(for voice: SpeakerDoubts.Voice) -> Person? {
        let excluded: Set<String> = speaker.isMe ? [] : Set([model.me?.id].compactMap { $0 })
        guard let best = model.voiceLibrary.rank(voice.group.centroid, excluding: excluded, without: detail.meeting.id).first,
              best.similarity >= model.settings.voiceStrictness.thresholds.suggestion,
              let person = model.person(best.personId) else { return nil }
        return person
    }

    /// The speakers moved lines came from that are still in the meeting.
    private func origins(of lines: [Segment]) -> [String] {
        Set(lines.compactMap(\.movedFromKey)).filter { detail.speaker(for: $0) != nil }.sorted()
    }
}

/// One line in question, as a line of lyrics: bold among the lines around it, and faded while another one plays. A
/// click plays from here, the context menu answers for this line alone.
private struct LyricLine<Actions: View>: View {
    enum Look { case still, playing, dimmed }

    let line: Segment
    let look: Look
    let canPlay: Bool
    let play: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Button(action: play) {
            Text(line.text)
                .font(Platform.isMobile ? .body.weight(.semibold) : .system(size: 14.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(look == .dimmed ? 0.4 : 1)
                .animation(.easeOut(duration: 0.25), value: look)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .disabled(!canPlay)
        .contextMenu { actions() }
        .help("Ab hier abspielen, \(TimeFormat.clock(line.start))")
        .accessibilityLabel(line.text)
    }
}
