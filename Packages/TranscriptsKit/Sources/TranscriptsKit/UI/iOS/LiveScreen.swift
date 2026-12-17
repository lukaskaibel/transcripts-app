#if os(iOS)
import SwiftUI

/// The running recording as a sheet over the app, as Music shows the song that plays: the words as they are spoken,
/// and the bar with the recording's buttons in reach of the thumb. Closing it keeps the recording running; the bar above
/// the tabs brings it back.
struct LiveScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.wideLayout) private var wide
    @State private var tab = LiveTab.words

    var body: some View {
        NavigationStack {
            Group {
                if let session = model.recording {
                    LivePage(session: session, tab: $tab, bottomRoom: 88)
                        .overlay(alignment: .bottom) {
                            RecordingControls(session: session, isOpen: true) {}
                                .padding(.horizontal, 12)
                                .frame(height: 62)
                                .glassEffect(.regular.interactive(), in: Capsule())
                                .frame(maxWidth: 560)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                        }
                } else {
                    MobileEmptyState(systemImage: "waveform", title: String(localized: "Keine Aufnahme"), message: String(localized: "Die Aufnahme ist beendet."))
                }
            }
            .background(Theme.panel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Schließen"))
                    .accessibilityHint(Text("Die Aufnahme läuft weiter"))
                    .accessibilityIdentifier("live.close")
                }
                if model.isRecording {
                    ToolbarItem(placement: .principal) { LiveTabPicker(tab: $tab) }
                }
            }
        }
        .environment(\.compactLayout, !wide)
        .tint(Theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationSizing(.page)
    }
}
#endif
