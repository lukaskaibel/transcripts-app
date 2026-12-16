import SwiftUI

/// Recording or failed: what the meeting is waiting for. While it is finished, `FinishingView` says so.
struct StatusBanner: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail

    var body: some View {
        switch detail.meeting.status {
        case .recording:
            banner {
                RecordingDot()
                Text("Aufnahme läuft").font(.uiMedium)
                Text("Das Transkript unten ist vorläufig.").foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Live-Transkript") { model.request(.live) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .failed:
            banner {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Verarbeitung fehlgeschlagen").font(.uiMedium)
                    if let message = detail.meeting.errorMessage {
                        Text(message).font(.small).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button("Erneut versuchen") { model.reprocess(detail.meeting.id) }.buttonStyle(SecondaryButtonStyle())
            }
        case .ready, .processing:
            EmptyView()
        }
    }

    private func banner<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) { content() }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.suggestion))
            .padding(.bottom, 22)
    }
}

/// Playing a meeting back: a floating bar over the page, as the system's own players float over their content.
struct PlayerBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        HStack(spacing: 10) {
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.panel)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.text))
            }
            .buttonStyle(PlainPressStyle())
            .keyboardShortcut(.space, modifiers: [])
            .help(player.isPlaying ? "Pause (Leertaste)" : "Abspielen (Leertaste)")
            IconButton(systemName: "gobackward.15", label: String(localized: "15 Sekunden zurück")) { player.skip(-15) }
            IconButton(systemName: "goforward.15", label: String(localized: "15 Sekunden vor")) { player.skip(15) }
            Text(TimeFormat.clock(player.currentTime)).font(.small).monospacedDigit().foregroundStyle(Theme.textSecondary)
            Slider(value: Binding(get: { player.currentTime }, set: { value in Task { await player.seek(to: value) } }), in: 0...max(player.duration, 1))
                .controlSize(.small)
                .frame(minWidth: 60)
            Text(TimeFormat.clock(player.duration)).font(.small).monospacedDigit().foregroundStyle(Theme.textTertiary)
            IconButton(systemName: "xmark", label: String(localized: "Wiedergabe schließen"), size: 24) { player.stop() }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(height: 46)
        .frame(maxWidth: 560)
        .glassEffect(.regular, in: Capsule())
    }
}

extension AppModel {
    /// Plays a meeting from where it stopped, or pauses it.
    func togglePlayback(of meetingId: String) {
        if player.meetingId == meetingId {
            player.toggle()
        } else {
            Task { await player.play(meetingId: meetingId, from: 0) }
        }
    }
}
