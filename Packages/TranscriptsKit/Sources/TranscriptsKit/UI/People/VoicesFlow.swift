import SwiftUI

/// Who is who in a meeting. It asks about one voice at a time, as Photos asks about a face: the voice plays, the app
/// says whom it thinks it is and why, and Yes or Someone Else settles it. Or it lists everyone who spoke, to change any
/// of them. The Mac shows it in a popover on the meeting's page or as a sheet, iPhone and iPad as a sheet. Return says
/// yes, Space plays the voice again, → skips it and Escape stops for now.
struct VoicesFlow: View {
    /// Where it begins.
    enum Start: Equatable {
        /// With the voices that wait for a name, one after another: those of the meeting, or all of them.
        case next
        /// With everyone who spoke in the meeting.
        case list
        /// With one voice, and ends with it.
        case speaker(String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let meetingId: String?
    let start: Start
    /// What the app isn't sure about, by speaker, and the way into reviewing it.
    var doubts: [String: SpeakerDoubts] = [:]
    var review: ((MeetingSpeaker) -> Void)?

    private enum Step {
        case list
        case question
        case picker
        case done
    }

    /// The voice that is asked about.
    private struct Item {
        var speaker: MeetingSpeaker
        var meeting: Meeting
        var quotes: [String]
        var choices: [PersonChoice]
        var guess: PersonChoice? { choices.first.flatMap { $0.isGuess ? $0 : nil } }
    }

    @State private var step = Step.question
    @State private var queue: [VoiceReview] = []
    @State private var position = 0
    @State private var current: Item?
    @State private var named = 0
    @FocusState private var focused: Bool

    var body: some View {
        flow
            .modifier(FlowPanel(isLarge: step == .picker))
            .onAppear(perform: begin)
            .onDisappear { model.player.stop() }
    }

    private var flow: some View {
        Group {
            switch step {
            case .list: list
            case .question: if let current { question(current) }
            case .picker: if let current { picker(current) }
            case .done: done
            }
        }
        .focusable(step == .question)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.rightArrow) {
            guard step == .question, start == .next else { return .ignored }
            advance()
            return .handled
        }
        .onKeyPress(.space) {
            guard step == .question else { return .ignored }
            playSample()
            return .handled
        }
    }

    // MARK: One voice

    private func question(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowHeader(title: title(item), isQuiet: true, back: start == .list ? { step = .list } : nil,
                       skip: start == .next && position + 1 < queue.count ? { advance() } : nil, close: close)
            sample(item)
            HStack(spacing: 12) {
                Avatar(kind: item.guess.map { .person(name: $0.name) } ?? .unknown(label: item.speaker.label), size: Platform.isMobile ? 48 : 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.guess.map { String(localized: "Ist das \($0.name)?", comment: "naming a voice: whom the app thinks it is") } ?? String(localized: "Wer ist das?"))
                        .font(Platform.isMobile ? .title3.bold() : .system(size: 18, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if item.guess == nil {
                        Text("Im Gespräch fiel kein Name, und die Stimme klingt nach niemandem, den du schon benannt hast.", comment: "naming a voice the app has no guess for")
                            .font(Platform.isMobile ? .subheadline : .small)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let reasons = item.guess?.reasons, !reasons.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(reasons, id: \.self) { reason in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: reason.systemImage).font(.system(size: 11)).frame(width: 16)
                            Text(reason.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(Platform.isMobile ? .subheadline : .ui)
                .foregroundStyle(Theme.textSecondary)
            }
            answers(item)
        }
    }

    private func title(_ item: Item) -> String {
        if start == .next, queue.count > 1 {
            let place = String(localized: "Stimme \(min(position + 1, queue.count)) von \(queue.count)", comment: "naming voices one after another: which one this is")
            // Going through several meetings, it helps to know which one this was.
            return meetingId == nil ? "\(place), \(item.meeting.title)" : place
        }
        return start == .list || model.selectedMeetingId == item.meeting.id ? item.speaker.displayLabel : item.meeting.title
    }

    /// The voice to listen to, with what it said.
    private func sample(_ item: Item) -> some View {
        SampleBox(
            meetingId: item.meeting.id, channel: item.speaker.channel,
            range: item.speaker.sampleStart.flatMap { start in item.speaker.sampleEnd.flatMap { $0 > start ? start...$0 : nil } },
            quotes: item.quotes, isPlaying: isPlaying, play: playSample
        )
    }

    private func answers(_ item: Item) -> some View {
        HStack(spacing: 10) {
            Button { step = .picker } label: {
                Text(item.guess == nil ? String(localized: "Name wählen", comment: "naming a voice: button that opens the list of people") : String(localized: "Jemand anderes", comment: "naming a voice: it is not the person the app guessed"))
                    .fontWeight(.medium)
                    .foregroundStyle(item.guess == nil ? Theme.onColor : Theme.text)
                    .modifier(AnswerShape(fill: item.guess == nil ? Theme.accentFill : Theme.text.opacity(0.08)))
            }
            .accessibilityIdentifier("naming.other")
            .debugFrame("naming.other")
            if let guess = item.guess {
                Button { answer { model.assign(item.speaker, to: guess) } } label: {
                    Text("Ja, das ist \(guess.firstName)", comment: "naming a voice: confirm the person the app guessed")
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.onColor)
                        .modifier(AnswerShape(fill: Theme.accentFill))
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("naming.yes")
                .debugFrame("naming.yes")
            }
        }
        .buttonStyle(PlainPressStyle())
        .font(Platform.isMobile ? .callout : .system(size: 13.5))
    }

    private struct AnswerShape: ViewModifier {
        var fill: Color

        func body(content: Content) -> some View {
            content
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .frame(height: Platform.isMobile ? 50 : 34)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
    }

    private func picker(_ item: Item) -> some View {
        let speaker = item.speaker
        return PersonPicker(
            choices: item.choices,
            back: pickerLeadsBack(item) ? { step = speaker.needsReview ? .question : .list } : nil,
            close: close,
            choose: { choice in answer { model.assign(speaker, to: choice) } },
            nobody: speaker.personId == nil
                ? (String(localized: "Niemand Bestimmtes"), { answer(counts: false) { model.ignoreVoice(speaker) } })
                : (String(localized: "Zuordnung entfernen"), { answer(counts: false) { model.unassign(speaker) } })
        )
    }

    private func pickerLeadsBack(_ item: Item) -> Bool {
        item.speaker.needsReview || start == .list
    }

    // MARK: Everyone

    private var list: some View {
        let speakers = detail?.speakers.sorted { lhs, rhs in
            // What is open first, you last, in between whoever spoke the most.
            if lhs.needsReview != rhs.needsReview { return lhs.needsReview }
            if lhs.isMe != rhs.isMe { return !lhs.isMe }
            return lhs.talkTime > rhs.talkTime
        } ?? []
        return VStack(alignment: .leading, spacing: 10) {
            FlowHeader(title: String(localized: "Stimmen", comment: "title: everyone who spoke in a meeting"), close: close)
            ScrollView {
                VStack(spacing: 0) {
                    if let detail {
                        ForEach(speakers) { speaker in row(speaker, in: detail) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // A fixed height: the panel takes its size from its contents, and a list that can scroll has none of its own.
            .frame(height: Platform.isMobile ? CGFloat(speakers.count) * 60 : min(CGFloat(speakers.count) * 48, 400))
        }
    }

    private func row(_ speaker: MeetingSpeaker, in detail: MeetingDetail) -> some View {
        let guess = speaker.personId == nil ? detail.guesses(for: speaker).first?.name ?? speaker.suggestedName : nil
        let name = guess.map { String(localized: "Vermutlich \($0)", comment: "a voice without a name in the list: whom the app thinks it is") } ?? detail.settledName(for: speaker.key)
        return HStack(spacing: 12) {
            Avatar(kind: detail.avatarKind(for: speaker.key), size: Platform.isMobile ? 36 : 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Platform.isMobile ? .body.weight(.medium) : .system(size: 14, weight: .medium)).lineLimit(1)
                Text(TimeFormat.duration(speaker.talkTime)).font(.small).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 6)
            if let doubt = doubts[speaker.key], !doubt.isEmpty, let review {
                Button { review(speaker) } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: Platform.isMobile ? 19 : 15))
                        .foregroundStyle(doubt.voices.isEmpty ? Theme.textTertiary : Theme.warning)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainPressStyle())
                .help(help(doubt))
                .accessibilityLabel(help(doubt))
                .debugFrame("review.\(speaker.key)")
            }
            if speaker.needsReview {
                Button("Zuordnen") { ask(speaker, in: detail) }
                    .buttonStyle(SecondaryButtonStyle())
                    .debugFrame("voices.assign.\(speaker.key)")
            } else if !speaker.isMe {
                Button { ask(speaker, in: detail) } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.text.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(PlainPressStyle())
                .help("Klicken, um den Sprecher zu ändern")
                .accessibilityLabel("Andere Person")
                .debugFrame("voices.change.\(speaker.key)")
            }
        }
        .frame(height: Platform.isMobile ? 60 : 48)
    }

    private func help(_ doubts: SpeakerDoubts) -> String {
        !doubts.voices.isEmpty
            ? String(localized: "Klingt nach \(doubts.voices.count + 1) Stimmen", comment: "plural: one speaker's lines sound like this many voices")
            : String(localized: "\(doubts.moved.count) Zeilen von der App hierher verschoben", comment: "plural: lines the app moved to this speaker")
    }

    private var done: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.text)
            Text(named > 0 ? "Alle Stimmen haben einen Namen." : "Keine Stimme wartet auf einen Namen.")
                .font(Platform.isMobile ? .headline : .system(size: 15, weight: .semibold))
            Text("Die App erkennt die Stimmen jetzt auch in anderen Meetings und sortiert dort nach.")
                .font(Platform.isMobile ? .subheadline : .ui)
                .foregroundStyle(Theme.textSecondary)
            Button("Fertig") { close() }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
                .accessibilityIdentifier("voices.done")
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
    }

    // MARK: Playing

    private var isPlaying: Bool {
        guard let current else { return false }
        return model.player.isPlaying && model.player.meetingId == current.meeting.id && model.player.stopAt != nil
    }

    private func playSample() {
        guard let current, let start = current.speaker.sampleStart, let end = current.speaker.sampleEnd else { return }
        if isPlaying {
            model.player.pause()
        } else {
            Task { await model.player.play(meetingId: current.meeting.id, from: start, until: end) }
        }
    }

    // MARK: Going through them

    /// The meeting whose voices are listed, as the model reads it now.
    private var detail: MeetingDetail? {
        if let detail = model.detail, detail.meeting.id == meetingId { return detail }
        return meetingId.flatMap { try? model.database.detail(of: $0) }
    }

    private func begin() {
        switch start {
        case .list:
            step = .list
        case .next:
            queue = model.voicesToName().filter { meetingId == nil || $0.speaker.meetingId == meetingId }
            load()
        case .speaker(let key):
            if let detail, let speaker = detail.speaker(for: key) { ask(speaker, in: detail) } else { step = .done }
        }
    }

    /// One voice: the question while it has no name, the list of people to change it.
    private func ask(_ speaker: MeetingSpeaker, in detail: MeetingDetail) {
        current = item(for: speaker, in: detail)
        step = speaker.needsReview ? .question : .picker
        if step == .question {
            focused = true
            playSample()
        }
    }

    private func answer(counts: Bool = true, _ action: () -> Void) {
        model.player.stop()
        action()
        if counts { named += 1 }
        switch start {
        case .next: advance()
        case .list: step = .list
        case .speaker: close()
        }
    }

    private func advance() {
        position += 1
        load()
    }

    private func close() {
        model.player.stop()
        if case .naming = model.overlay { model.overlay = nil }
        dismiss()
    }

    /// The next voice that still waits: naming one voice can let the app recognise others by itself.
    private func load() {
        model.player.stop()
        while position < queue.count {
            let review = queue[position]
            if let detail = try? model.database.detail(of: review.speaker.meetingId),
               let speaker = detail.speaker(for: review.speaker.key), speaker.needsReview {
                ask(speaker, in: detail)
                return
            }
            position += 1
        }
        step = .done
    }

    /// What the sample plays is what the panel shows; without a sample, the voice's longest line.
    private func item(for speaker: MeetingSpeaker, in detail: MeetingDetail) -> Item {
        var lines = detail.sampleLines(of: speaker)
        if lines.isEmpty {
            lines = detail.segments.filter { $0.speakerKey == speaker.key }.max { $0.duration < $1.duration }.map { [$0] } ?? []
        }
        let choices = model.choices(for: speaker, in: detail).filter { $0.id != speaker.personId }
        return Item(speaker: speaker, meeting: detail.meeting, quotes: lines.prefix(2).map { String($0.text.prefix(140)) }, choices: choices)
    }
}
