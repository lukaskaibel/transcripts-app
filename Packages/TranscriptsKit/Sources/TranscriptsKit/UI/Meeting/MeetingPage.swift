import SwiftUI

/// A meeting as one page to read from top to bottom: the title, a sentence that says when it was and with whom, the
/// summary, the transcript, and the facts small at the end. The Mac, iPhone and iPad put it into their own scroll views.
struct MeetingPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let detail: MeetingDetail
    /// The panel with everyone who spoke is open.
    @Binding var showsVoices: Bool
    /// What was clicked to open it, in the line under the title's own space: the panel points there.
    @State private var voicesAnchor: CGRect?
    @State private var lineOrigin = CGPoint.zero
    @State private var bubblesFrame = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: compact ? 14 : 28) {
                VStack(alignment: .leading, spacing: 5) {
                    EditableText(text: detail.meeting.title, font: .pageTitle) { model.rename(meetingId: detail.meeting.id, to: $0) }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    MeetingLine(detail: detail, showsVoices: $showsVoices, anchor: $voicesAnchor)
                        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(Self.header)).origin } action: { lineOrigin = $0 }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if detail.meeting.status == .ready {
                    let shares = TalkShare.of(detail.speakers) { $0.flatMap { detail.people[$0] } }
                    if shares.count > 1 {
                        MeetingBubbles(shares: shares) {
                            voicesAnchor = bubblesFrame.offsetBy(dx: -lineOrigin.x, dy: -lineOrigin.y)
                            showsVoices = true
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.header)) } action: { bubblesFrame = $0 }
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
            }
            .coordinateSpace(.named(Self.header))
            .padding(.bottom, 24)
            let finishing = model.finishing(detail.meeting)
            if let finishing {
                FinishingView(detail: detail, finishing: finishing)
                    .transition(.opacity)
            }
            // The live words wait out of sight until the exact ones replace them.
            if detail.meeting.status != .processing {
                VStack(alignment: .leading, spacing: 0) {
                    StatusBanner(detail: detail)
                    if finishing == nil { SummarySection(detail: detail) }
                    if !detail.markers.isEmpty, detail.meeting.status != .recording {
                        MarkersSection(detail: detail)
                            .padding(.bottom, 32)
                    }
                    TranscriptSection(detail: detail)
                    MeetingFacts(detail: detail)
                        .padding(.top, 40)
                }
                .transition(.opacity)
            }
        }
        .foregroundStyle(Theme.text)
        .animation(.smooth(duration: 0.5), value: detail.meeting.status)
        .animation(.smooth(duration: 0.5), value: model.processingMeetingId)
        .animation(.smooth(duration: 0.5), value: model.justFinished.contains(detail.meeting.id))
    }

    private static let header = "meeting.header"
}

/// Everyone who spoke, beside the meeting's title, each as large as their part of the conversation. A click lists them.
private struct MeetingBubbles: View {
    @Environment(\.compactLayout) private var compact
    var shares: [TalkShare]
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            TalkBubbles(shares: shares, box: CGSize(width: compact ? 104 : 144, height: compact ? 80 : 90), gap: 3, largest: compact ? 54 : 62, showsNames: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(String(localized: "Gesprächsanteile", comment: "accessibility: the circles in a meeting's header that show how much everyone spoke"))
        .accessibilityValue(shares.map(\.text).joined(separator: "; "))
        .accessibilityIdentifier("meeting.bubbles")
        .debugFrame("meeting.bubbles")
    }
}

/// "Heute um 10:00, 42 Minuten, mit Anna, Thomas und 2 Stimmen ohne Namen". The names lead to everyone who spoke, the
/// voices without one to naming them.
struct MeetingLine: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    @Binding var showsVoices: Bool
    /// What the panel points at, in this line's space; the line itself when nil.
    @Binding var anchor: CGRect?
    /// Each speaker's lines grouped by voice, worked out in the background whenever the lines change.
    @State private var voiceGroups: [String: [SpeakerVoices.Group]] = [:]
    /// The speaker whose doubtful lines the panel asks about, instead of listing everyone.
    @State private var reviewing: String?
    @State private var doubtsFrame = CGRect.zero

    private static let space = "meeting.line"

    var body: some View {
        let doubts = doubts
        let (text, links) = sentence
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            LinkedSentence(text: text, links: links) { id, place in
                anchor = place
                if id == "open" { model.startNaming(detail.meeting.id) } else { showsVoices = true }
            }
            .font(Platform.isMobile ? .subheadline : .system(size: 14))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("voices.name")
            if !doubts.isEmpty {
                Button {
                    anchor = doubtsFrame
                    // With one voice in doubt there is nothing to pick from.
                    reviewing = doubts.count == 1 ? doubts.keys.first : nil
                    showsVoices = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: Platform.isMobile ? 16 : 13))
                        .foregroundStyle(Theme.textTertiary)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(PlainPressStyle())
                .help(String(localized: "Einige Zeilen passen vielleicht nicht zu ihrer Stimme", comment: "tooltip: the app isn't sure who said some lines of the meeting"))
                .accessibilityLabel(String(localized: "Einige Zeilen passen vielleicht nicht zu ihrer Stimme", comment: "tooltip: the app isn't sure who said some lines of the meeting"))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { doubtsFrame = $0 }
                .debugFrame("meeting.doubts")
            }
        }
        .debugFrame("meeting.line")
        .coordinateSpace(.named(Self.space))
        .popover(isPresented: panel, attachmentAnchor: .rect(anchor.map { .rect($0) } ?? .bounds), arrowEdge: .bottom) {
            VoicesPanel(detail: detail, naming: naming, doubts: doubts, reviewing: reviewing, close: close)
        }
        .task(id: linesSignature) {
            let segments = detail.segments
            let groups = await Task.detached(priority: .userInitiated) { SpeakerVoices.groups(of: segments) }.value
            guard !Task.isCancelled else { return }
            voiceGroups = groups
        }
    }

    // MARK: The panel

    /// The voices still without a name are asked about here (on iPhone and iPad in a sheet of their own).
    private var naming: Bool {
        #if os(macOS)
        model.namesOnPage
        #else
        false
        #endif
    }

    private var panel: Binding<Bool> {
        Binding(get: { naming || showsVoices }, set: { if !$0 { close() } })
    }

    private func close() {
        showsVoices = false
        reviewing = nil
        anchor = nil
        if naming { model.overlay = nil }
    }

    // MARK: The sentence

    private var sentence: (String, [SentenceLink]) {
        let start = detail.meeting.startedAt
        let when = String(localized: "\(TimeFormat.dayTitle(start)) um \(TimeFormat.time(start))", comment: "a meeting's day and time: “Today at 10:00”, “Friday, October 2 at 10:00”")
        guard detail.meeting.duration > 0 else { return (when, []) }
        let length = TimeFormat.longDuration(detail.meeting.duration)
        guard detail.speakersSettled else { return ("\(when), \(length)", []) }
        let speakers = detail.speakers.sorted { $0.talkTime > $1.talkTime }
        let names = speakers.filter { !$0.isMe }.compactMap { $0.personId.flatMap { detail.people[$0] } }.filter { !$0.isMe }.map(\.firstName)
        let shown = names.count > 6 ? Array(names.prefix(5)) : names
        var links = shown.map { SentenceLink(text: $0, id: "voices", isUnderlined: false) }
        if names.count > shown.count {
            links.append(SentenceLink(text: String(localized: "\(names.count - shown.count) weitere", comment: "plural: at the end of a list of names, how many more people"), id: "voices"))
        }
        let open = speakers.filter { $0.isWorthAsking(among: detail.speakers) }.count
        if open > 0 {
            links.append(SentenceLink(text: String(localized: "\(open) Stimmen ohne Namen", comment: "plural: voices in a meeting nobody has named yet"), id: "open"))
        }
        guard !links.isEmpty else { return ("\(when), \(length)", []) }
        return (String(localized: "\(when), \(length), mit \(Strings.list(links.map(\.text)))", comment: "under a meeting's title: when it was, how long, and a list of the people in it: “Today at 10:00, 42 minutes, with Anna and Thomas”"), links)
    }

    // MARK: What the app isn't sure about

    /// Changes whenever a line moves to another speaker or in or out of its voice.
    private var linesSignature: [String] {
        detail.segments.map { "\($0.id ?? 0)\($0.speakerKey)\($0.voiceIgnored ? "-" : "")\($0.embedding == nil ? "" : "v")" }
    }

    private var doubts: [String: SpeakerDoubts] {
        guard detail.meeting.status == .ready else { return [:] }
        return Dictionary(uniqueKeysWithValues: detail.speakers.map { ($0.key, doubts(of: $0)) }).filter { !$0.value.isEmpty }
    }

    /// What the app isn't sure about in a speaker's lines: the groups of them worth naming on their own, those that
    /// sound clearly different and not like the speaker as other meetings know them (short answers often do), and the
    /// other lines it moved here. Lines the user put somewhere are settled.
    private func doubts(of speaker: MeetingSpeaker) -> SpeakerDoubts {
        let all = voiceGroups[speaker.key] ?? []
        var doubts = SpeakerDoubts(main: all.first)
        let groups = SpeakerVoices.notable(all)
        if groups.count > 1 {
            let own = speaker.personId ?? (speaker.isMe ? model.me?.id : nil)
            let threshold = model.settings.voiceStrictness.thresholds.suggestion
            let lines = Dictionary(detail.segments.compactMap { line in line.id.map { ($0, line) } }, uniquingKeysWith: { first, _ in first })
            for (index, group) in groups.enumerated().dropFirst() {
                if let own, let best = model.voiceLibrary.rank(group.centroid, without: detail.meeting.id).first,
                   best.personId == own, best.similarity >= threshold { continue }
                let open = group.segmentIds.compactMap { lines[$0] }.filter { $0.placement != .user }.sorted { $0.start < $1.start }
                guard open.reduce(0, { $0 + $1.duration }) >= SpeakerVoices.minimumSpeech else { continue }
                doubts.voices.append(SpeakerDoubts.Voice(number: index + 1, group: group, lines: open))
            }
        }
        // A moved line that sounds like one of those groups is asked about with it.
        let grouped = Set(doubts.voices.flatMap(\.lines).compactMap(\.id))
        doubts.moved = detail.segments.filter { $0.speakerKey == speaker.key && $0.placement == .app && !grouped.contains($0.id ?? -1) }
        return doubts
    }
}

/// The panel under the meeting's title: everyone who spoke, or the question about one speaker's lines in doubt.
private struct VoicesPanel: View {
    let detail: MeetingDetail
    /// The voices without a name are asked about instead.
    var naming: Bool
    var doubts: [String: SpeakerDoubts]
    @State var reviewing: String?
    var close: () -> Void

    var body: some View {
        if let reviewing, let speaker = detail.speaker(for: reviewing) {
            VoiceReviewPanel(detail: detail, speaker: speaker, doubts: doubts[speaker.key] ?? SpeakerDoubts(), back: { self.reviewing = nil }, close: close)
        } else {
            VoicesFlow(meetingId: detail.meeting.id, start: naming ? .next : .list, doubts: doubts) { reviewing = $0.key }
        }
    }
}

/// The moments marked while recording; a click plays from there.
struct MarkersSection: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Markierungen").font(.pageHeading).accessibilityAddTraits(.isHeader)
            ForEach(detail.markers) { marker in
                Button {
                    Task { await model.player.play(meetingId: detail.meeting.id, from: max(0, marker.time - 5)) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(TimeFormat.clock(marker.time)).font(.small).monospacedDigit().foregroundStyle(Theme.textTertiary)
                        Text(marker.text.isEmpty ? String(localized: "Markierung") : marker.text).font(.reading).foregroundStyle(Theme.textBody)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainPressStyle())
                .disabled(!AudioArchiver.hasAudio(meetingId: detail.meeting.id))
                .help("Hier abspielen")
            }
        }
    }
}

/// The last lines of the page: where the recording comes from, its language, who was invited, how it was transcribed.
private struct MeetingFacts: View {
    let detail: MeetingDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !line.isEmpty { Text(line) }
            if !detail.meeting.attendees.isEmpty {
                Text("Eingeladen: \(detail.meeting.attendees.map(\.name).joined(separator: ", "))", comment: "at the end of a meeting: everyone the calendar invited; the argument is a list of names")
            }
            if let model = detail.meeting.transcriptionModel { Text("Lokal transkribiert · \(model)") }
        }
        .font(.small)
        .foregroundStyle(Theme.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private var line: String {
        var parts: [String] = []
        if let source = detail.meeting.source { parts.append(source) }
        if detail.meeting.origin == .importedFile { parts.append(String(localized: "Importiert", comment: "the meeting comes from an imported audio file")) }
        if let language = detail.meeting.language, let name = AppLocale.current.localizedString(forLanguageCode: language) { parts.append(name) }
        return parts.joined(separator: " · ")
    }
}
