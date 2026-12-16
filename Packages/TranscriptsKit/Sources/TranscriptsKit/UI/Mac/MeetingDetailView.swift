#if os(macOS)
import AppKit
import SwiftUI

/// A meeting's page in the Mac's window, with its buttons in the toolbar and the player at the bottom.
struct MeetingDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let detail: MeetingDetail
    @State private var deleting = false
    @State private var showsVoices = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                MeetingPage(detail: detail, showsVoices: $showsVoices)
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, compact ? 22 : 40)
                    .padding(.top, compact ? 4 : 18)
                    .padding(.bottom, 60)
                    .frame(maxWidth: .infinity)
            }
            .onChange(of: model.focusedSegmentId, initial: true) { _, id in
                guard let id else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation(Theme.spring) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // A voice sample has its own button; the bar is for playing the meeting.
            if model.player.meetingId == detail.meeting.id, !showsVoices, !model.namesOnPage {
                PlayerBar()
                    .padding(.horizontal, compact ? 14 : 24)
                    .padding(.vertical, 10)
                    .transition(.opacity.combined(with: .offset(y: 10)))
            }
        }
        .animation(Theme.overlay, value: model.player.meetingId)
        .onChange(of: model.showsLive) { _, shown in if shown { showsVoices = false } }
        .toolbar { toolbar }
        .onKeyPress(.escape) {
            guard model.overlay == nil else { return .ignored }
            model.goBack()
            return .handled
        }
        .onChange(of: detail.summary?.createdAt, initial: true) { _, written in
            if let written { model.markSummaryRead(detail.meeting.id, written: written) }
        }
        .confirmationDialog("„\(detail.meeting.title)“ löschen?", isPresented: $deleting) {
            Button("Löschen", role: .destructive) { model.deleteMeeting(detail.meeting.id) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Transkript, Zusammenfassung und Aufnahme werden gelöscht.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !model.showsLive {
            BackToolbarItem(model: model)
            ToolbarSpacer(.flexible)
            // Just stopped, by mistake or for a break: one click and it goes on.
            if model.recentlyStoppedMeeting?.id == detail.meeting.id {
                ToolbarItem {
                    Button {
                        Task { await model.resumeRecording(detail.meeting.id) }
                    } label: {
                        Label("Weiter aufnehmen", systemImage: "record.circle")
                    }
                    .help("Weiter aufnehmen (⇧⌘R): die Aufnahme geht nach dem Ende weiter")
                }
                ToolbarSpacer(.fixed)
            }
            if AudioArchiver.hasAudio(meetingId: detail.meeting.id), detail.meeting.status == .ready || detail.meeting.status == .failed {
                ToolbarItem {
                    Button { model.togglePlayback(of: detail.meeting.id) } label: {
                        let playing = model.player.meetingId == detail.meeting.id && model.player.isPlaying
                        Label(playing ? String(localized: "Pause") : String(localized: "Abspielen"), systemImage: playing ? "pause.fill" : "play.fill")
                    }
                    .help("Aufnahme abspielen")
                }
                ToolbarSpacer(.fixed)
            }
            ToolbarItemGroup {
                Menu {
                    Button("Als Markdown kopieren", systemImage: "doc.on.doc") {
                        model.copyToClipboard(model.markdown(for: detail), toast: String(localized: "Meeting kopiert", comment: "toast: the whole meeting was copied as Markdown"))
                    }
                    if detail.summary != nil {
                        Button("Zusammenfassung kopieren", systemImage: "text.quote") {
                            model.copyToClipboard(SummaryText.markdown(detail), toast: String(localized: "Zusammenfassung kopiert", comment: "toast"))
                        }
                    }
                    Button("Transkript kopieren", systemImage: "text.alignleft") { model.copyTranscript(detail) }
                    Button("Als Markdown sichern …", systemImage: "square.and.arrow.down") { model.exportMarkdown(detail) }
                } label: {
                    Label("Exportieren", systemImage: "square.and.arrow.up")
                }
                .menuIndicator(.hidden)
                .help("Exportieren")
                .disabled(detail.segments.isEmpty)
                Menu {
                    if detail.speakersSettled, !detail.speakers.isEmpty {
                        Button(String(localized: "Stimmen …", comment: "menu: everyone who spoke in the meeting, to name or change them"), systemImage: "person.wave.2") { showsVoices = true }
                        Divider()
                    }
                    MeetingMenuItems(meetingId: detail.meeting.id) { deleting = true }
                } label: {
                    Label("Mehr", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .help("Mehr")
            }
        }
    }
}

extension AppModel {
    /// The meeting before or after the one on screen, in the list's order.
    func stepMeeting(by offset: Int) {
        guard let id = selectedMeetingId, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard rows.indices.contains(target) else { return }
        selectedMeetingId = rows[target].id
    }
}
#endif
