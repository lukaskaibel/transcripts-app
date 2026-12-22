import SwiftUI

// What the start page is made of, on the Mac as on iPhone and iPad: the meeting to record now, in a box of its own; the
// calendar's meetings still to come, one quiet line each; and the recordings, each with its people.

/// The meeting that runs or starts within minutes: when, what, and with whom, and a click anywhere records it.
struct SpotlightCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    /// The calendar meeting, or nil for a call that isn't in the calendar.
    var meeting: UpcomingMeeting?
    var call: String?
    var now: Date
    @State private var hovering = false

    private static let buttonHeight: CGFloat = Platform.isMobile ? 48 : 40

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 18 : 20) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(when).fontWeight(.semibold).foregroundStyle(Theme.text)
                    if let span { Text(span).foregroundStyle(Theme.textSecondary) }
                }
                .font(Platform.isMobile ? .subheadline : .system(size: 13.5))
                .lineLimit(1)
                Text(title)
                    .font(Platform.isMobile ? .title.bold() : .system(size: compact ? 25 : 28, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                if let meeting, !meeting.attendees.isEmpty {
                    HStack(spacing: 10) {
                        AvatarStack(kinds: meeting.attendees.map { .person(name: $0.name) }, size: Platform.isMobile ? 32 : 30, ground: Theme.card)
                        // As many names as there is room for, the rest counted, rather than a list cut off.
                        ViewThatFits(in: .horizontal) {
                            ForEach([3, 2, 1], id: \.self) { Text(Strings.list(meeting.shortNames($0))) }
                        }
                        .font(Platform.isMobile ? .subheadline : .system(size: 13.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !compact { Spacer(minLength: 16) }
                buttons.fixedSize(horizontal: !compact, vertical: false)
            }
        }
        .padding(compact ? 20 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Theme.card)
                .shadow(color: .black.opacity(hovering ? 0.15 : 0.1), radius: hovering ? 26 : 20, y: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.text.opacity(0.08), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onTapGesture(perform: record)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.2), value: hovering)
        .contextMenu {
            if let meeting { NotMineItems(meeting: meeting) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spotlight-\(meeting?.eventId ?? "call")")
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if let url = meeting?.joinURL {
                Button {
                    Platform.open(url)
                } label: {
                    Text("Beitreten")
                        .font(Platform.isMobile ? .callout.weight(.medium) : .system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .frame(height: Self.buttonHeight)
                        .background(Capsule().fill(Theme.text.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PlainPressStyle())
                .accessibilityIdentifier("spotlight.join")
            }
            Button(action: record) {
                HStack(spacing: 8) {
                    Image(systemName: "circle.fill").font(.system(size: 10))
                    Text("Aufnehmen").lineLimit(1)
                }
                .frame(maxWidth: compact ? .infinity : nil)
            }
            .buttonStyle(RecordingButtonStyle(height: Self.buttonHeight))
            .accessibilityIdentifier("spotlight.record")
            .debugFrame("spotlight.record")
        }
    }

    private func record() {
        Task { await model.startRecording(event: meeting) }
    }

    private var title: String {
        meeting?.title ?? String(localized: "Nicht im Kalender", comment: "start page: title of a call that runs without a calendar meeting")
    }

    /// "Beginnt in 4 Min.", "Läuft seit 3 Min.".
    private var when: String {
        guard let meeting else { return String(localized: "\(call ?? "") nutzt gerade das Mikrofon") }
        let relative = TimeFormat.relative(to: meeting.start, now: now)
        return meeting.start > now
            ? String(localized: "Beginnt \(relative)", comment: "a meeting starts; the argument is like “in 5 min.” or “now”")
            : String(localized: "Läuft \(relative)", comment: "a meeting is running; the argument is like “for 3 min.” or “now”")
    }

    /// "10:00–10:45, Zoom".
    private var span: String? {
        guard let meeting else { return nil }
        return ["\(TimeFormat.time(meeting.start))–\(TimeFormat.time(meeting.end))", meeting.app].compactMap { $0 }.joined(separator: ", ")
    }
}

extension UpcomingMeeting {
    /// First names of who is invited, the last ones counted: "Anna, Thomas, Jonas und 3 weitere". Never "und 1 weitere",
    /// which takes as much room as the name.
    func shortNames(_ count: Int) -> [String] {
        let names = attendees.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
        guard names.count > count + 1 else { return names }
        return Array(names.prefix(count)) + [String(localized: "\(names.count - count) weitere", comment: "plural: at the end of a list of names, how many more people")]
    }
}

/// The sizes the rows of the start page share, so recordings and calendar meetings stand in line.
private enum RowMetrics {
    static let picture: CGFloat = Platform.isMobile ? 48 : 44
    static let gap: CGFloat = Platform.isMobile ? 13 : 14
    static let title = Platform.isMobile ? Font.body.weight(.medium) : Font.system(size: 14, weight: .medium)
    static let line = Platform.isMobile ? Font.subheadline : Font.system(size: 12.5)
}

/// A meeting that was recorded: who was in it and said how much, the title, a line about it, and when it was. A dot marks a summary not
/// read yet.
struct HomeRow: View {
    /// What stands in front of it.
    enum Picture: Equatable {
        case people([TalkShare])
        /// How far it is, or nil where that can't be told.
        case finishing(Double?)
        case waiting
        case recording
        case failed
    }

    var picture: Picture
    var title: String
    var line: String?
    var time: String
    var isNew = false

    var body: some View {
        HStack(spacing: RowMetrics.gap) {
            ZStack {
                switch picture {
                case .people(let shares): TalkPicture(shares: shares, size: RowMetrics.picture).transition(.opacity)
                case .finishing(let progress): FinishingRing(progress: progress, size: RowMetrics.picture * 0.72).transition(.opacity)
                case .waiting: FinishingRing(isWaiting: true, size: RowMetrics.picture * 0.72).transition(.opacity)
                case .recording: RecordingDot(size: 10)
                case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: RowMetrics.picture * 0.42)).foregroundStyle(Theme.warning)
                }
            }
            .frame(width: RowMetrics.picture, height: RowMetrics.picture)
            VStack(alignment: .leading, spacing: Platform.isMobile ? 3 : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(RowMetrics.title)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if isNew {
                            Circle().fill(Theme.text).frame(width: 6, height: 6)
                                .accessibilityLabel(Text("Neue Zusammenfassung", comment: "accessibility: the meeting has a summary not read yet"))
                        }
                    }
                    Spacer(minLength: 0)
                    Text(time)
                        .font(RowMetrics.line)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                if let line {
                    Text(line)
                        .font(RowMetrics.line)
                        .foregroundStyle(picture == .failed ? Theme.warning : Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Platform.isMobile ? 11 : 9)
        .contentShape(Rectangle())
    }
}

extension HomeRow {
    /// A recording's row: the first sentence of its summary, or what it is waiting for.
    @MainActor
    init(row: MeetingRow, time: String, model: AppModel) {
        let overview = row.summaryOverview?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finishing = model.finishing(row.meeting)
        var picture = Picture.people(TalkShare.of(row.speakers, person: model.person))
        var line: String?
        if let finishing {
            picture = finishing.isWaiting ? .waiting : .finishing(finishing.progress)
            line = finishing.isFinished
                ? String(localized: "Fertig", comment: "processing step: everything is done")
                : finishing.isWaiting
                ? String(localized: "Wartet", comment: "processing step: waiting in line to be transcribed")
                : String(localized: "Wird fertiggestellt", comment: "after a recording: the meeting is being transcribed and summarized")
        } else if row.meeting.status == .failed {
            picture = .failed
            line = String(localized: "Fehler bei der Verarbeitung")
        } else if row.meeting.status == .recording {
            picture = .recording
            line = String(localized: "Aufnahme läuft")
        } else if model.isSummarizing(row.id) {
            line = String(localized: "Wird zusammengefasst …", comment: "start page: the meeting's summary is being written")
        } else if let overview, !overview.isEmpty {
            line = overview
        } else {
            let names = model.firstNames(in: row)
            line = [TimeFormat.longDuration(row.meeting.duration), names.isEmpty ? nil : String(localized: "mit \(Strings.list(names))", comment: "after a meeting's app or length: the people in it; the argument is a list of first names")]
                .compactMap { $0 }.joined(separator: ", ")
        }
        self.init(picture: picture, title: row.meeting.title, line: line, time: time, isNew: model.hasNewSummary(row))
    }
}

/// A calendar meeting still to come, in one quiet line: its time where a recording has its people, then the title, and
/// who is invited. The next one is in ink and says how soon it is.
struct PlannedRow: View {
    @Environment(\.compactLayout) private var compact
    var meeting: UpcomingMeeting
    var now: Date
    var isNext = false

    var body: some View {
        HStack(spacing: RowMetrics.gap) {
            Text(TimeFormat.time(meeting.start))
                .font(RowMetrics.line)
                .monospacedDigit()
                .foregroundStyle(isNext ? Theme.text : Theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: RowMetrics.picture)
            // In a narrow list the title needs the line for itself.
            let isStacked = compact || Platform.isMobile
            let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(meeting.title)
                    .font(isNext ? RowMetrics.title : (Platform.isMobile ? .body : .system(size: 14)))
                    .foregroundStyle(isNext ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                if isNext {
                    Text(TimeFormat.relative(to: meeting.start, now: now))
                        .font(RowMetrics.line)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize()
                }
            }
            Spacer(minLength: 8)
            AvatarStack(kinds: meeting.attendees.map { .person(name: $0.name) }, size: Platform.isMobile ? 24 : 22)
                .accessibilityHidden(true)
        }
        .frame(minHeight: Platform.isMobile ? 46 : 38)
        .padding(.vertical, isNext && (compact || Platform.isMobile) ? 6 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension AppModel {
    /// The first names of who spoke in a meeting, without the user.
    func firstNames(in row: MeetingRow) -> [String] {
        row.speakers.filter { !$0.isMe }.compactMap { person($0.personId) }.filter { !$0.isMe }.map(\.firstName)
    }
}

/// With the day's title: the date, and whose voices wait for a name, which is a link.
struct HomeStatusLine: View {
    @Environment(AppModel.self) private var model
    /// The day stands in front, unless the page's title says it.
    var now: Date?

    static func day(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: AppLocale.current).weekday(.wide).day().month(.wide)) }

    var body: some View {
        let voices = model.reviews.count
        let day = now.map(Self.day)
        let link = voices > 0 ? SentenceLink(text: String(localized: "\(voices) Stimmen ohne Namen", comment: "plural: voices in a meeting nobody has named yet"), id: "voices") : nil
        if day != nil || link != nil {
            LinkedSentence(text: [day, link?.text].compactMap { $0 }.joined(separator: " · "), links: [link].compactMap { $0 }) { _, _ in model.startNaming() }
                .font(Platform.isMobile ? .subheadline : .system(size: 13.5))
                .accessibilityIdentifier("home.open")
        }
    }
}

/// A part of a sentence that can be clicked.
struct SentenceLink {
    var text: String
    var id: String
    /// Underlined, as links are. Off for what is worth reading but not asking for a click, such as a name.
    var isUnderlined = true
}

/// A sentence with parts that can be clicked.
struct LinkedSentence: View {
    var text: String
    var links: [SentenceLink]
    /// What was clicked, and where it stands in the sentence.
    var action: (String, CGRect) -> Void

    var body: some View {
        sentence
            .foregroundStyle(Theme.textSecondary)
            // A button over the words of each link: a link inside the text gives no feedback and a small target.
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { geometry in
                    ForEach(Array(Self.targets(in: layouts, geometry).enumerated()), id: \.offset) { _, target in
                        LinkTarget(link: links[target.link]) { action(links[target.link].id, target.rect) }
                            .frame(width: target.rect.width + 4, height: target.rect.height + (Platform.isMobile ? 14 : 6))
                            .position(x: target.rect.midX, y: target.rect.midY)
                    }
                }
            }
    }

    /// The sentence with its links marked, so their places can be found once it is laid out.
    private var sentence: Text {
        var result = Text(verbatim: "")
        var rest = Substring(text)
        for (index, link) in links.enumerated() {
            guard let range = rest.range(of: link.text) else { continue }
            let words = Text(verbatim: link.text)
                .foregroundStyle(link.isUnderlined ? Theme.text : Theme.textSecondary)
                .underline(link.isUnderlined, color: Theme.textTertiary.opacity(0.6))
                .customAttribute(LinkAttribute(index: index))
            result = Text("\(result)\(Text(verbatim: String(rest[..<range.lowerBound])))\(words)")
            rest = rest[range.upperBound...]
        }
        return Text("\(result)\(Text(verbatim: String(rest)))")
    }

    private struct LinkAttribute: TextAttribute {
        var index: Int
    }

    /// Where each link stands; one that runs over the end of a line has a place on both.
    private static func targets(in layouts: Text.LayoutKey.Value, _ geometry: GeometryProxy) -> [(link: Int, rect: CGRect)] {
        var targets: [(link: Int, rect: CGRect)] = []
        for anchored in layouts {
            let origin = geometry[anchored.origin]
            for line in anchored.layout {
                var inLine: [Int: CGRect] = [:]
                for run in line {
                    guard let link = run[LinkAttribute.self]?.index else { continue }
                    let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                    inLine[link] = inLine[link].map { $0.union(rect) } ?? rect
                }
                targets += inLine.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            }
        }
        return targets
    }
}

/// What catches the click on a link of a sentence.
private struct LinkTarget: View {
    var link: SentenceLink
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Theme.text.opacity(hovering ? 0.07 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .onHover { hovering = $0 }
        #if os(macOS)
        .pointerStyle(.link)
        #endif
        .accessibilityLabel(link.text)
        .debugFrame("link.\(link.id)")
    }
}

/// A row on a page, with a light ground while the pointer is on it. The ground comes and goes at once, as in the
/// system's own lists: fading, it would trail behind a pointer that runs down the page.
struct PageRow<Label: View>: View {
    var action: () -> Void
    @ViewBuilder var label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .background {
                    if hovering {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.text.opacity(0.045)).padding(.horizontal, -12).transition(.identity)
                    }
                }
        }
        .buttonStyle(PlainPressStyle())
        .onHover { hovering = $0 }
    }
}

/// A heading between the rows of the start page: "Letzte Woche".
struct HomeHeading: View {
    var title: String

    var body: some View {
        Text(title)
            .font(Platform.isMobile ? .subheadline.weight(.semibold) : .system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

extension EnvironmentValues {
    /// A window as narrow as a phone: the Mac's small window, an iPhone.
    @Entry var compactLayout = Platform.isMobile
}
