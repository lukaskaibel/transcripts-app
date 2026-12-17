#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

/// The start page, as on the Mac: the meeting to record now in a box of its own, today, and everything before. A tap
/// opens a meeting (beside the list on a wide iPad); a planned one offers to record it.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.wideLayout) private var wide
    @State private var deleting: MeetingRow?
    @State private var showsTomorrow = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let agenda = model.agenda(now: context.date)
            Group {
                if model.rows.isEmpty && agenda.today.isEmpty && agenda.tomorrow.isEmpty {
                    empty
                } else {
                    list(agenda: agenda, now: context.date)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .navigationTitle(Text("Heute"))
        .toolbar {
            ImportToolbarItem()
            SettingsToolbarItem()
        }
        .confirmationDialog(
            "„\(deleting?.meeting.title ?? "")“ löschen?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { row in
            Button("Löschen", role: .destructive) {
                navigation.forget(meeting: row.id)
                model.deleteMeeting(row.id)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Transkript, Zusammenfassung und Aufnahme werden gelöscht.")
        }
    }

    private var empty: some View {
        MobileEmptyState(
            systemImage: "waveform",
            title: String(localized: "Noch keine Meetings"),
            message: String(localized: "Leg das \(Platform.deviceName) in die Mitte des Tisches und tippe auf „Aufnehmen“. Du kannst auch eine Aufnahme aus Dateien oder Sprachmemos importieren.", comment: "iPhone or iPad")
        ) {
            VStack(spacing: 10) {
                Button("Aufnahme starten") { Task { await model.startRecording() } }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Datei importieren …") { navigation.importing = true }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func list(agenda: Agenda, now: Date) -> some View {
        // One recording at a time: while one runs, nothing else asks to be recorded.
        let spotlight = model.isRecording ? [] : Array(agenda.spotlight(now: now).prefix(2))
        let later = (model.isRecording ? agenda.spotlight(now: now) : []) + agenda.later(now: now)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HomeStatusLine(now: now)
                    if showsEngine { EngineStatusLine() }
                }
                .modifier(PlainListRow(bottom: 16))
                ForEach(spotlight) { meeting in
                    SpotlightCard(meeting: meeting, now: now)
                        .environment(\.compactLayout, true)
                        .modifier(PlainListRow(bottom: 18))
                }
                ForEach(later) { meeting in plannedRow(meeting, now: now, isNext: spotlight.isEmpty && meeting == later.first) }
                ForEach(agenda.recordedToday) { row in
                    meetingRow(row, time: TimeFormat.time(row.meeting.startedAt))
                }
                if spotlight.isEmpty, later.isEmpty, agenda.recordedToday.isEmpty, !model.isRecording {
                    Text("Heute steht nichts an.", comment: "start page: no meetings today, neither planned nor recorded")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textTertiary)
                        .modifier(PlainListRow(top: 10, bottom: 10))
                }
                if !agenda.tomorrow.isEmpty { tomorrow(agenda.tomorrow, now: now) }
            }
            ForEach(agenda.earlier) { group in
                Section {
                    HomeHeading(title: group.title(now: now))
                        .modifier(PlainListRow(top: 28, bottom: 4))
                    ForEach(group.rows) { row in meetingRow(row, time: group.time(of: row)) }
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .contentMargins(.bottom, 12, for: .scrollContent)
    }

    /// Loading the models, or a problem with them. A meeting being processed says so in its row.
    private var showsEngine: Bool {
        guard !model.isRecording, model.processingMeetingId == nil else { return false }
        switch model.engineState {
        case .preparing, .failed: return true
        default: return !model.modelsDownloaded
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func tomorrow(_ meetings: [UpcomingMeeting], now: Date) -> some View {
        Button {
            withAnimation(Theme.spring) { showsTomorrow.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(String(localized: "Morgen · \(meetings.count) Termine", comment: "plural: start page, how many calendar meetings tomorrow has"))
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(showsTomorrow ? 90 : 0))
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .modifier(PlainListRow(sides: 0))
        .accessibilityIdentifier("agenda.tomorrow")
        if showsTomorrow {
            ForEach(meetings) { meeting in plannedRow(meeting, now: now) }
        }
    }

    private func plannedRow(_ meeting: UpcomingMeeting, now: Date, isNext: Bool = false) -> some View {
        Button {
            navigation.sheet = .upcoming(meeting)
        } label: {
            PlannedRow(meeting: meeting, now: now, isNext: isNext)
                .padding(.horizontal, 20)
        }
        .buttonStyle(RowButtonStyle())
        .modifier(PlainListRow(sides: 0))
        .accessibilityHint(Text("Zeigt, wer eingeladen ist, und nimmt auf"))
        .accessibilityIdentifier("planned-\(meeting.eventId)")
        .contextMenu { NotMineItems(meeting: meeting) }
        .swipeActions(edge: .trailing) {
            Button {
                Task { await model.startRecording(event: meeting) }
            } label: {
                Label("Aufnehmen", systemImage: "record.circle")
            }
            .tint(Theme.recordingFill)
        }
    }

    private func meetingRow(_ row: MeetingRow, time: String) -> some View {
        let selected = wide && navigation.meetingInSplit[.meetings] == row.id
        return Button {
            // The meeting being recorded opens where it is running: the live transcript.
            if model.recording?.meetingId == row.id {
                navigation.showsLive = true
            } else {
                navigation.open(meeting: row.id)
            }
        } label: {
            HomeRow(row: row, time: time, model: model)
                .padding(.horizontal, 20)
        }
        .buttonStyle(RowButtonStyle())
        .modifier(PlainListRow(sides: 0, background: selected ? Theme.selected : Theme.panel))
        .accessibilityIdentifier("meeting-\(row.id)")
        .contextMenu {
            MeetingMenuItems(meetingId: row.id) { deleting = row }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if row.meeting.status != .recording {
                Button(role: .destructive) {
                    deleting = row
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
        }
    }
}

/// A row of a plain list without the list's own insets and lines: only the page's margins.
struct PlainListRow: ViewModifier {
    var sides: CGFloat = 20
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var background = Theme.panel

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, sides)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets())
            .listRowBackground(background)
            .listRowSeparator(.hidden)
    }
}

/// A calendar meeting that hasn't been recorded, in a sheet: the same card the Mac shows in a popover.
struct UpcomingSheet: View {
    @Environment(\.dismiss) private var dismiss
    var meeting: UpcomingMeeting
    @State private var height: CGFloat = 300

    var body: some View {
        ScrollView {
            UpcomingPopover(meeting: meeting) { dismiss() }
                .padding(.horizontal, 6)
                .padding(.top, 14)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.panel)
        // As tall as the card, so the meetings stay in view above it.
        .presentationDetents([.height(height + 20), .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
