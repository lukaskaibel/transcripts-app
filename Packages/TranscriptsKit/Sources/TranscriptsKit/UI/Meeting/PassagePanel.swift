import SwiftUI

/// Who said this passage, asked the way a voice is named: the passage to listen to, everyone who spoke in the meeting,
/// and the way to anyone else. Below that, the voice itself can be given to someone, everywhere in the meeting.
struct PassagePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let detail: MeetingDetail
    let speakerKey: String
    /// The passage's lines, one after another by one speaker.
    let lines: [Segment]

    private enum Step {
        case people
        case picker
        case voice
    }

    @State private var step = Step.people

    var body: some View {
        Group {
            switch step {
            case .people:
                people.modifier(FlowPanel())
            case .picker:
                PersonPicker(choices: model.choices(for: nil, in: detail), back: { step = .people }, close: close) { choice in
                    model.assignLines(lines.compactMap(\.id), in: detail.meeting.id, to: choice)
                    close()
                }
                .modifier(FlowPanel(isLarge: true))
            case .voice:
                VoicesFlow(meetingId: detail.meeting.id, start: .speaker(speakerKey))
            }
        }
        .onDisappear { if step != .voice { model.player.stop() } }
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: 14) {
            FlowHeader(title: String(localized: "Wer sagt das?", comment: "title: who said this passage of the transcript"), close: close)
            SampleBox(meetingId: detail.meeting.id, channel: lines.first?.channel ?? .system, range: range, quotes: [quote], isPlaying: isPlaying, play: play)
            VStack(spacing: 0) {
                ForEach(here) { person in
                    let isCurrent = person.id == currentId
                    row(person.isMe ? Strings.me : person.name, isCurrent: isCurrent) {
                        Avatar(kind: person.isMe ? .me(name: person.name) : .person(name: person.name), size: Platform.isMobile ? 32 : 26)
                    } action: {
                        if !isCurrent { model.assignLines(lines.compactMap(\.id), in: detail.meeting.id, to: person.id) }
                        close()
                    }
                    .accessibilityIdentifier("passage.\(person.name)")
                    .debugFrame("passage.\(person.name)")
                }
                row(String(localized: "Jemand anderes …", comment: "menu: these lines were said by someone who isn't in the list")) { symbol("magnifyingglass") } action: { step = .picker }
                    .accessibilityIdentifier("passage.other")
                    .debugFrame("passage.other")
            }
            if let speaker, !speaker.isMe {
                Divider()
                row(speaker.needsReview
                    ? String(localized: "\(detail.settledName(for: speaker.key)) zuordnen …", comment: "menu: say who a voice without a name is; the argument is like “Speaker 2”")
                    : String(localized: "Alle Stellen von \(detail.settledName(for: speaker.key)) ändern …", comment: "menu: give everything this speaker said in the meeting to someone else")) { symbol("person.wave.2") } action: {
                        model.player.stop()
                        step = .voice
                    }
                    .accessibilityIdentifier("passage.voice")
                    .debugFrame("passage.voice")
            }
        }
    }

    private func row<Icon: View>(_ title: String, isCurrent: Bool = false, @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                icon()
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(.system(size: Platform.isMobile ? 15 : 12, weight: .semibold))
                }
            }
            .font(Platform.isMobile ? .body : .system(size: 14))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(height: Platform.isMobile ? 50 : 38)
            .hoverFill(radius: 10, fill: Theme.text.opacity(0.06))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        // The rows' text stands in line with the panel's, their ground a little further out.
        .padding(.horizontal, -8)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: Platform.isMobile ? 15 : 12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: Platform.isMobile ? 32 : 26, height: Platform.isMobile ? 32 : 26)
            .background(Circle().fill(Theme.text.opacity(0.07)))
    }

    private var speaker: MeetingSpeaker? { detail.speaker(for: speakerKey) }

    private var currentId: String? { speaker?.personId ?? (speaker?.isMe == true ? model.me?.id : nil) }

    /// Those with a name who spoke the most in the meeting, whoever the passage has now among them, and the user last.
    private var here: [Person] {
        var seen = Set<String>()
        let others = detail.speakers.filter { !$0.isMe }.sorted { $0.talkTime > $1.talkTime }
            .compactMap { $0.personId.flatMap { detail.people[$0] } }
            .filter { !$0.isMe && seen.insert($0.id).inserted }
        let shown = others.enumerated().filter { $0.offset < 6 || $0.element.id == currentId }.map(\.element)
        return shown + [model.me].compactMap { $0 }
    }

    private var quote: String { String(lines.map(\.text).joined(separator: " ").prefix(200)) }

    private var range: ClosedRange<Double>? {
        guard let start = lines.first?.start, let end = lines.last?.end, end > start else { return nil }
        return start...end
    }

    private var isPlaying: Bool { model.player.isPlaying && model.player.meetingId == detail.meeting.id && model.player.stopAt != nil }

    private func play() {
        guard let range else { return }
        if isPlaying {
            model.player.pause()
        } else {
            Task { await model.player.play(meetingId: detail.meeting.id, from: range.lowerBound, until: range.upperBound) }
        }
    }

    private func close() {
        model.player.stop()
        dismiss()
    }
}
