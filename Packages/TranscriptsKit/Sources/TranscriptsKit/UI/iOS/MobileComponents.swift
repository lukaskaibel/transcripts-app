#if os(iOS)
import SwiftUI

// MARK: - Rows

/// A list row that highlights while pressed, as a system row does, without tinting its text.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.selected : Color.clear)
            .contentShape(Rectangle())
            .hoverEffect(.highlight)
    }
}

/// The heading over a group of rows: a day, "Heute", "Zu bestätigen".
struct MobileSectionHeader<Trailing: View>: View {
    var title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.title3.bold()).foregroundStyle(Theme.text)
                if let count {
                    Text("\(count)").font(.ui).monospacedDigit().foregroundStyle(Theme.textTertiary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .background(Theme.panel)
        .listRowInsets(EdgeInsets())
        .accessibilityElement(children: .contain)
    }
}

extension MobileSectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

// MARK: - Empty and waiting

/// An empty or waiting screen: a line of explanation, sometimes with a button.
struct MobileEmptyState<Accessory: View>: View {
    var systemImage: String?
    var title: String
    var message: String
    var showsProgress = false
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(spacing: 10) {
            if showsProgress {
                ProgressView().padding(.bottom, 4)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.bottom, 4)
            }
            Text(title).font(.headline).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            accessory.padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension MobileEmptyState where Accessory == EmptyView {
    init(systemImage: String? = nil, title: String, message: String, showsProgress: Bool = false) {
        self.init(systemImage: systemImage, title: title, message: message, showsProgress: showsProgress) { EmptyView() }
    }
}

// MARK: - Status

/// The dot and the words of what the app is doing: "Bereit · alles lokal", "Wird verarbeitet · 40 %".
struct EngineStatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            StatusIndicator()
                .frame(minWidth: 12)
            Text(model.statusText)
                .font(.small)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.statusText)
        .accessibilityHint(model.statusHelp)
    }
}

// MARK: - Toolbar

/// At the top right of each tab's first screen: the settings (the iPad's sidebar has them at the bottom).
struct SettingsToolbarItem: ToolbarContent {
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.wideLayout) private var wide

    var body: some ToolbarContent {
        if !wide {
            ToolbarItem(placement: .topBarTrailing) {
                Button { navigation.sheet = .settings(nil) } label: {
                    Label("Einstellungen", systemImage: "gearshape")
                }
                .accessibilityIdentifier("settings")
            }
        }
    }
}

/// On the iPhone's start page, beside the settings: takes in a recording made elsewhere (the iPad's sidebar has it).
struct ImportToolbarItem: ToolbarContent {
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.wideLayout) private var wide

    var body: some ToolbarContent {
        if !wide {
            ToolbarItem(placement: .topBarTrailing) {
                Button { navigation.importing = true } label: {
                    Label("Audiodatei importieren …", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("import")
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
    }
}

// MARK: - Recording

/// Above the tab bar on the iPhone, like the song that plays in Music: the way to start a recording from any tab,
/// and while one runs, its time, sound, pause and stop. Tapping it opens the live transcript.
struct RecordAccessory: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let session = model.recording {
            RecordingControls(session: session, isTight: placement == .inline) { navigation.showsLive = true }
                .padding(.leading, 10)
                .padding(.trailing, 6)
        } else {
            StartRecordingControl(isTight: placement == .inline, namesMeeting: navigation.tab != .meetings)
        }
    }
}

// MARK: - Toasts

/// The model's toasts at the top of the window: what just happened, sometimes with a button.
struct MobileToasts: View {
    @Environment(AppModel.self) private var model
    var navigation: MobileNavigation

    /// The toasts, but not "2 voices without a name" for the meeting on screen: the line under its title says so already.
    private var toasts: [AppModel.Toast] {
        model.toasts.filter { toast in
            guard case .nameVoices(let meetingId)? = toast.action else { return true }
            return !navigation.isShowing(meeting: meetingId)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(toasts) { toast in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(toast.isError ? Theme.warning : Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(toast.title).font(.uiSemibold).foregroundStyle(Theme.text)
                        if !toast.message.isEmpty {
                            Text(toast.message)
                                .font(.small)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let action = toast.action {
                            Button(action.title) {
                                model.dismissToast(toast.id)
                                model.perform(action)
                            }
                            .buttonStyle(PrimaryButtonStyle())
                            .padding(.top, 6)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        model.dismissToast(toast.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainPressStyle())
                    .accessibilityLabel(Text("Schließen"))
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 12)
                .frame(maxWidth: 520)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.popover))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.popoverBorder, lineWidth: 1))
                .shadow(color: Theme.shadow, radius: 18, y: 8)
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                    if value.translation.height < -10 { model.dismissToast(toast.id) }
                })
            }
        }
        .padding(.top, 4)
        .animation(Theme.overlay, value: model.toasts)
    }
}

extension View {
    /// The Mac's debug remote clicks controls by these names; iPhone and iPad are tested with UI tests instead.
    func debugFrame(_ id: String) -> some View { self }
}
#endif
