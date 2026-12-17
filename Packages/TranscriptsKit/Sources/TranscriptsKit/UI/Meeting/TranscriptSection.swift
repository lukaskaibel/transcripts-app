import SwiftUI

struct TranscriptSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let detail: MeetingDetail
    @State private var filter = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    private enum Item: Identifiable {
        /// A line; the first of a block carries the block's lines, which the name's menu gives to someone else.
        case line(Segment, block: [Int64]?)
        case marker(Marker)

        var id: String {
            switch self {
            case .line(let segment, _): "s\(segment.id ?? 0)"
            case .marker(let marker): "m\(marker.id ?? 0)"
            }
        }
    }

    private var items: [Item] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let segments = query.isEmpty ? detail.segments : detail.segments.filter { $0.text.lowercased().contains(query) }
        var result: [Item] = []
        var markers = query.isEmpty ? detail.markers : []
        var previous: Segment?
        var blockStart: Int?
        for segment in segments {
            while let marker = markers.first, marker.time <= segment.start {
                result.append(.marker(marker))
                markers.removeFirst()
                previous = nil
            }
            // Consecutive lines of one speaker read as one block, also over a moment's silence.
            let continues = previous.map { $0.speakerKey == segment.speakerKey && segment.start - $0.end < 30 } ?? false
            if continues, query.isEmpty, let start = blockStart, case .line(let first, let block?) = result[start] {
                result[start] = .line(first, block: block + [segment.id].compactMap { $0 })
                result.append(.line(segment, block: nil))
            } else {
                blockStart = result.count
                result.append(.line(segment, block: [segment.id].compactMap { $0 }))
            }
            previous = segment
        }
        result += markers.map { .marker($0) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // A narrow page has room for the field alone.
                if !searching || !compact {
                    Text("Transkript").font(.pageHeading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                }
                if searching {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        TextField("Im Transkript suchen", text: $filter)
                            .textFieldStyle(.plain)
                            .font(.small)
                            .focused($searchFocused)
                            .onExitCommand { closeSearch() }
                        if !filter.isEmpty {
                            Text("\(detail.segments.filter { $0.text.lowercased().contains(filter.lowercased()) }.count)")
                                .font(.tiny)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        IconButton(systemName: "xmark", label: String(localized: "Suche schließen"), size: 18) { closeSearch() }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(maxWidth: compact ? .infinity : 240)
                    .frame(height: Platform.isMobile ? 36 : 30)
                    .background(Capsule().fill(Theme.control))
                } else if !detail.segments.isEmpty {
                    IconButton(systemName: "magnifyingglass", label: String(localized: "Im Transkript suchen (⌘F)")) {
                        searching = true
                        searchFocused = true
                    }
                    .keyboardShortcut("f", modifiers: .command)
                }
                if !detail.segments.isEmpty {
                    CopyButton(help: "Ganzes Transkript kopieren") { model.copyTranscript(detail) }
                        .accessibilityIdentifier("transcript.copy")
                        .debugFrame("transcript.copy")
                }
            }
            .frame(height: Platform.isMobile ? 36 : 30)

            if detail.segments.isEmpty {
                Text(emptyText)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 14)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .line(let segment, let block):
                            TranscriptLine(detail: detail, segment: segment, block: block, highlight: filter)
                                .id(segment.id ?? 0)
                        case .marker(let marker):
                            Label {
                                Text(marker.text.isEmpty ? String(localized: "Markierung") : marker.text)
                            } icon: {
                                Image(systemName: "bookmark.fill").font(.system(size: 10))
                            }
                            .font(.smallMedium)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, 26)
                        }
                    }
                }
            }
        }
    }

    private var emptyText: String {
        switch detail.meeting.status {
        case .recording: String(localized: "Sobald jemand spricht, erscheint hier das Live-Transkript.")
        case .processing: String(localized: "Das Transkript erscheint, sobald die Verarbeitung fertig ist.")
        case .failed: String(localized: "Kein Transkript.")
        case .ready: String(localized: "In dieser Aufnahme wurde nicht gesprochen.")
        }
    }

    private func closeSearch() {
        filter = ""
        searching = false
    }
}

/// One line of the transcript. The first line of a block says who spoke, small and in the colour that person has
/// everywhere, so the words are what is read: a click on the name names the passage or the whole voice; a click on the
/// time plays from there. Nothing appears under the pointer: what comes and goes while reading flickers.
struct TranscriptLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let detail: MeetingDetail
    let segment: Segment
    /// The lines of the block this line starts, or nil for a line that continues one.
    let block: [Int64]?
    var highlight: String = ""
    @State private var asksWho = false

    private var showsHeader: Bool { block != nil }
    private var isFocused: Bool { model.focusedSegmentId != nil && model.focusedSegmentId == segment.id }
    private var isPlaying: Bool {
        model.player.meetingId == detail.meeting.id && model.player.isPlaying
            && model.player.currentTime >= segment.start && model.player.currentTime < segment.end + 0.3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsHeader {
                HStack(spacing: 8) {
                    if detail.speakersSettled { speakerName }
                    timestamp
                }
                // On the iPhone, text that can be selected reaches over its neighbours and would take the taps on the name.
                .zIndex(1)
            }
            Text(attributedText)
                .font(.reading)
                .lineSpacing(5)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, showsHeader ? 26 : 6)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? Theme.selectionFill : (isPlaying ? Theme.groupHeader : .clear))
                .padding(.top, showsHeader ? 20 : 2)
        )
        .padding(.horizontal, -8)
        .animation(Theme.quick, value: isPlaying)
    }

    private var speaker: MeetingSpeaker? { detail.speaker(for: segment.speakerKey) }

    /// The speaker's circle and name, which open who said this passage. Where the page has a margin the circle hangs in
    /// it, so the names stand in one line with the words.
    private var speakerName: some View {
        Button { asksWho = true } label: {
            HStack(spacing: 7) {
                if !hangs { circle(size: Platform.isMobile ? 22 : 20) }
                Text(detail.settledName(for: segment.speakerKey))
                    .font(Platform.isMobile ? .footnote.weight(.semibold) : .system(size: 12.5, weight: .semibold))
                    .foregroundStyle(nameColor)
            }
            .overlay(alignment: .leading) {
                if hangs { circle(size: 24).offset(x: -35) }
            }
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(PlainPressStyle())
        .fixedSize()
        .help(speaker?.needsReview == true ? "Klicken, um die Stimme zuzuordnen" : "Klicken, um den Sprecher zu ändern")
        .accessibilityIdentifier("line.speaker")
        .debugFrame("line.\(segment.id ?? 0).speaker")
        .popover(isPresented: $asksWho, arrowEdge: .bottom) {
            PassagePanel(detail: detail, speakerKey: segment.speakerKey, lines: passage)
        }
    }

    private var hangs: Bool { !compact && !Platform.isMobile }

    private func circle(size: CGFloat) -> some View {
        Avatar(kind: kind, size: size, isSoft: true)
    }

    private var person: Person? { speaker?.personId.flatMap { detail.people[$0] } }

    private var kind: Avatar.Kind {
        let name = detail.settledName(for: segment.speakerKey)
        if speaker?.isMe == true || person?.isMe == true { return .me(name: person?.name ?? model.me?.name ?? name) }
        return person.map { .person(name: $0.name) } ?? .unknown(label: name)
    }

    private var nameColor: Color {
        if case .person(let name) = kind { return Theme.tint(for: name).ink }
        return Theme.textSecondary
    }

    private var passage: [Segment] {
        guard let block else { return [segment] }
        let ids = Set(block)
        return detail.segments.filter { $0.id.map(ids.contains) ?? false }
    }

    private var hasAudio: Bool { AudioArchiver.hasAudio(meetingId: detail.meeting.id) }

    private var timestamp: some View {
        Button {
            play()
        } label: {
            Text(TimeFormat.clock(segment.start))
                .font(.tiny)
                .monospacedDigit()
                .foregroundStyle(Theme.textTertiary)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(PlainPressStyle())
        .help("Ab hier abspielen")
        .disabled(!hasAudio)
    }

    private func play() {
        Task { await model.player.play(meetingId: detail.meeting.id, from: max(0, segment.start - 0.3)) }
    }

    private var attributedText: AttributedString {
        var text = AttributedString(segment.text)
        let query = highlight.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return text }
        var searchRange = text.startIndex..<text.endIndex
        while let range = text[searchRange].range(of: query, options: .caseInsensitive) {
            text[range].backgroundColor = Theme.selectionFill
            text[range].foregroundColor = Theme.accent
            searchRange = range.upperBound..<text.endIndex
        }
        return text
    }
}
