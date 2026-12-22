#if os(macOS)
import SwiftUI

/// ⌘K: finds meetings, people, what was said in any transcript, and commands. Before a word is typed it shows the
/// meetings of the last days, as the start page does.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var query = ""
    @State private var highlighted = 0
    @State private var hits: [SearchHit] = []
    @State private var height: CGFloat = 380
    @FocusState private var focused: Bool

    private struct Entry: Identifiable {
        enum Content {
            case command(String, detail: String? = nil, systemImage: String, shortcut: String)
            case meeting(MeetingRow)
            case person(PersonStats)
            case hit(SearchHit)
        }

        var id: String
        var section: String
        var content: Content
        var action: () -> Void
    }

    private var text: String { query.trimmingCharacters(in: .whitespaces) }

    private var entries: [Entry] {
        let text = text
        func meeting(_ row: MeetingRow, _ section: String) -> Entry {
            Entry(id: "m-\(row.id)", section: section, content: .meeting(row)) {
                model.focusedSegmentId = nil
                model.select(row.id)
            }
        }
        guard !text.isEmpty else {
            return model.rows.prefix(6).map { meeting($0, String(localized: "Zuletzt", comment: "search: heading over the last meetings, before anything is typed")) }
        }
        var result = commands.filter { entry in
            guard case .command(let title, _, _, _) = entry.content else { return false }
            return title.localizedCaseInsensitiveContains(text)
        }
        result += model.rows.filter { $0.meeting.title.localizedCaseInsensitiveContains(text) }.prefix(6).map { meeting($0, String(localized: "Meetings")) }
        result += model.peopleStats.filter { $0.person.name.localizedCaseInsensitiveContains(text) }.prefix(4).map { stats in
            Entry(id: "p-\(stats.person.id)", section: String(localized: "Personen"), content: .person(stats)) { model.open(person: stats.person.id) }
        }
        result += hits.map { hit in
            Entry(id: "h-\(hit.id)", section: String(localized: "Im Transkript", comment: "command palette section: lines found in transcripts"), content: .hit(hit)) {
                model.select(hit.segment.meetingId)
                model.focusedSegmentId = hit.segment.id
            }
        }
        return result
    }

    private var commands: [Entry] {
        func command(_ id: String, _ title: String, detail: String? = nil, _ image: String, _ shortcut: String, _ action: @escaping () -> Void) -> Entry {
            Entry(id: id, section: String(localized: "Befehle"), content: .command(title, detail: detail, systemImage: image, shortcut: shortcut), action: action)
        }
        var result = [
            model.isRecording
                ? command("stop", String(localized: "Aufnahme beenden"), "stop.circle", "⌘R") { Task { await model.stopRecording() } }
                : command("record", String(localized: "Aufnahme starten"), "record.circle", "⌘R") { Task { await model.startRecording() } },
        ]
        if model.isRecording {
            result.append(command("live", String(localized: "Live-Transkript"), "quote.bubble", "⌘L") { model.request(.live) })
        }
        if let detail = model.detail, model.section == .meetings, model.canResume(detail.meeting) {
            result.append(command("resume", String(localized: "Weiter aufnehmen"), detail: detail.meeting.title, "record.circle", "⇧⌘R") {
                Task { await model.resumeRecording(detail.meeting.id) }
            })
        }
        return result + [
            command("meetings", String(localized: "Heute"), "waveform", "⌘1") { model.select(nil) },
            command("people", AppModel.Section.people.title, "person.2", "⌘2") { model.show(.people) },
            command("settings", String(localized: "Einstellungen"), "gearshape", "⌘,") { openSettings() },
        ]
    }

    var body: some View {
        let entries = entries
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(Theme.textTertiary)
                TextField("Suchen", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit { run(entries) }
                    .onKeyPress(.downArrow) {
                        highlighted = min(highlighted + 1, max(entries.count - 1, 0))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        highlighted = max(highlighted - 1, 0)
                        return .handled
                    }
                    .onExitCommand { model.overlay = nil }
            }
            .padding(.horizontal, 22)
            .frame(height: 58)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if entries.isEmpty, !text.isEmpty {
                            Text("Nichts gefunden").foregroundStyle(Theme.textTertiary).padding(.horizontal, 12).padding(.vertical, 8)
                        }
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            if index == 0 || entries[index - 1].section != entry.section {
                                HomeHeading(title: entry.section)
                                    .padding(.horizontal, 12)
                                    .padding(.top, index == 0 ? 0 : 14)
                                    .padding(.bottom, 4)
                            }
                            Button {
                                highlighted = index
                                run(entries)
                            } label: {
                                row(entry)
                                    .padding(.horizontal, 12)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.text.opacity(index == highlighted ? 0.06 : 0)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainPressStyle())
                            .id(entry.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(height, 420))
                .onChange(of: highlighted) { _, index in
                    if entries.indices.contains(index) { proxy.scrollTo(entries[index].id) }
                }
            }
        }
        .foregroundStyle(Theme.text)
        .frame(maxWidth: 620)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.popover))
        .shadow(color: Theme.shadow, radius: 30, y: 14)
        .onAppear { focused = true }
        .onChange(of: query) { _, text in
            highlighted = 0
            hits = (try? model.database.search(text, limit: 20)) ?? []
        }
    }

    @ViewBuilder
    private func row(_ entry: Entry) -> some View {
        switch entry.content {
        case .meeting(let row):
            HomeRow(row: row, time: TimeFormat.compactDay(row.meeting.startedAt), model: model)
        case .person(let stats):
            PersonRow(stats: stats)
        case .command(let title, let detail, let image, let shortcut):
            HStack(spacing: 12) {
                Image(systemName: image).font(.system(size: 14)).foregroundStyle(Theme.textSecondary).frame(width: 30)
                Text(title).font(.system(size: 14, weight: .medium))
                if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                Spacer(minLength: 8)
                Text(shortcut).font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary)
            }
            .frame(minHeight: 42)
        case .hit(let hit):
            VStack(alignment: .leading, spacing: 2) {
                Text(SearchSnippet.attributed(hit.snippet)).font(.system(size: 14)).lineLimit(2).multilineTextAlignment(.leading)
                Text(verbatim: "\(hit.meetingTitle), \(TimeFormat.clock(hit.segment.start))").font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
    }

    private func run(_ entries: [Entry]) {
        guard entries.indices.contains(highlighted) else { return }
        model.overlay = nil
        entries[highlighted].action()
    }
}
#endif
