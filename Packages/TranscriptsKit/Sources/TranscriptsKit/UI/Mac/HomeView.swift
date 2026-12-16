#if os(macOS)
import AppKit
import SwiftUI

/// The start page: the meeting to record now in a box of its own, then today, newest first, and everything before.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    @Environment(\.openSettings) private var openSettings
    @State private var dropTargeted = false
    @State private var deleting: MeetingRow?
    /// The calendar meeting whose popover is open.
    @State private var planned: String?
    @State private var showsTomorrow = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let agenda = model.agenda(now: context.date)
            if model.rows.isEmpty && agenda.today.isEmpty && agenda.tomorrow.isEmpty {
                emptyState
            } else {
                page(agenda: agenda, now: context.date)
            }
        }
        .toolbar { toolbar }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadDroppedFiles(providers)
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Theme.panel.opacity(0.85))
                    .overlay(Text("Audiodatei hier ablegen zum Transkribieren").font(.uiMedium).foregroundStyle(Theme.accent))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog(
            "„\(deleting?.meeting.title ?? "")“ löschen?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { row in
            Button("Löschen", role: .destructive) { model.deleteMeeting(row.id) }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Transkript, Zusammenfassung und Aufnahme werden gelöscht.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !model.showsLive, model.openDetail == nil {
            ToolbarSpacer(.flexible)
            ProfileToolbarItem(model: model) { openSettings() }
        }
    }

    private var emptyState: some View {
        EmptyState(systemImage: "waveform", title: String(localized: "Noch keine Meetings"), message: String(localized: "Starte eine Aufnahme mit ⌘R oder über die Menüleiste. Du kannst auch eine Audiodatei hierher ziehen."))
    }

    // MARK: The page

    private func page(agenda: Agenda, now: Date) -> some View {
        // One recording at a time: while one runs, nothing else asks to be recorded.
        let spotlight = model.isRecording ? [] : Array(agenda.spotlight(now: now).prefix(2))
        let later = (model.isRecording ? agenda.spotlight(now: now) : []) + agenda.later(now: now)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Heute").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                    HomeStatusLine(now: now)
                    StatusLine()
                }
                .padding(.bottom, 20)
                VStack(spacing: 14) {
                    ForEach(spotlight) { meeting in SpotlightCard(meeting: meeting, now: now) }
                    if spotlight.isEmpty, !model.isRecording, let call = model.detector.activeCall {
                        SpotlightCard(call: call.appName, now: now)
                    }
                }
                .padding(.bottom, spotlight.isEmpty && (model.isRecording || model.detector.activeCall == nil) ? 0 : 20)
                ForEach(later) { meeting in plannedRow(meeting, now: now, isNext: spotlight.isEmpty && meeting == later.first) }
                if !later.isEmpty, !agenda.recordedToday.isEmpty { Color.clear.frame(height: 10) }
                ForEach(agenda.recordedToday) { row in
                    recordedRow(row, time: TimeFormat.time(row.meeting.startedAt))
                }
                if spotlight.isEmpty, later.isEmpty, agenda.recordedToday.isEmpty, !model.isRecording {
                    Text("Heute steht nichts an.", comment: "start page: no meetings today, neither planned nor recorded")
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 10)
                }
                if !agenda.tomorrow.isEmpty { tomorrow(agenda.tomorrow, now: now) }
                ForEach(agenda.earlier) { group in
                    HomeHeading(title: group.title(now: now)).padding(.top, 28).padding(.bottom, 6)
                    ForEach(group.rows) { row in recordedRow(row, time: group.time(of: row)) }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, compact ? 22 : 40)
            .padding(.top, compact ? 4 : 18)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .animation(.smooth(duration: 0.35), value: spotlight.map(\.id))
        }
    }

    private func recordedRow(_ row: MeetingRow, time: String) -> some View {
        let isRunning = model.recording?.meetingId == row.id
        return PageRow {
            if isRunning { model.request(.live) } else { model.select(row.id) }
        } label: {
            HomeRow(row: row, time: time, model: model)
        }
        .contextMenu { MeetingMenuItems(meetingId: row.id) { deleting = row } }
        .debugFrame("agenda.\(row.id)")
    }

    private func plannedRow(_ meeting: UpcomingMeeting, now: Date, isNext: Bool = false) -> some View {
        PageRow {
            planned = meeting.id
        } label: {
            PlannedRow(meeting: meeting, now: now, isNext: isNext)
        }
        .contextMenu { NotMineItems(meeting: meeting) }
        .popover(isPresented: Binding(get: { planned == meeting.id }, set: { if !$0 { planned = nil } }), arrowEdge: .trailing) {
            UpcomingPopover(meeting: meeting) { planned = nil }
        }
        .debugFrame("agenda.\(meeting.eventId)")
    }

    @ViewBuilder
    private func tomorrow(_ meetings: [UpcomingMeeting], now: Date) -> some View {
        Button {
            withAnimation(Theme.spring) { showsTomorrow.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(String(localized: "Morgen · \(meetings.count) Termine", comment: "plural: start page, how many calendar meetings tomorrow has"))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(showsTomorrow ? 90 : 0))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .debugFrame("agenda.tomorrow")
        if showsTomorrow {
            ForEach(meetings) { meeting in plannedRow(meeting, now: now) }
        }
    }

    private func loadDroppedFiles(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.importAudio([url]) }
            }
        }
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

/// Under the day's title, only while something is going on: loading the models, or a problem with them. Ready needs
/// no line, and a meeting being processed says so in its row.
struct StatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if showsStatus {
            HStack(spacing: 8) {
                StatusIndicator()
                Text(model.statusText)
                    .font(.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.top, 2)
            .help(model.statusHelp)
        }
    }

    private var showsStatus: Bool {
        guard model.recording == nil, model.processingMeetingId == nil else { return false }
        switch model.engineState {
        case .preparing, .failed: return true
        default: return !model.modelsDownloaded
        }
    }
}
#endif
