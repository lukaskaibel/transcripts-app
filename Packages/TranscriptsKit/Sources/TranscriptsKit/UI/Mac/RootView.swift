#if os(macOS)
import AppKit
import SwiftUI

/// The main window: one page at a time and no sidebar. What leads somewhere floats at the bottom, as on the iPhone: the
/// tabs, the recording and the search in one row, or above each other in a window as narrow as a phone. The running
/// recording waits there, as the song in Music does, and opens over the page as a sheet. A meeting slides over the page
/// it was opened from and leaves only the recording's bar.
public struct RootView: View {
    @Environment(AppModel.self) private var model

    public init() {}

    public var body: some View {
        Group {
            if model.settings.onboardingDone {
                MainLayout()
                    .frame(minWidth: 380, minHeight: 520)
                    .transition(.opacity)
            } else {
                OnboardingView()
                    .foregroundStyle(Theme.text)
                    .toolbar(removing: .title)
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                    .frame(minWidth: 940, minHeight: 600)
                    .transition(.opacity)
            }
        }
        .font(.ui)
        .tint(Theme.accent)
        .animation(Theme.overlay, value: model.settings.onboardingDone)
    }
}

struct MainLayout: View {
    @Environment(AppModel.self) private var model
    @State private var compact = false
    @State private var liveTab = LiveTab.words
    @State private var importing = false

    var body: some View {
        ZStack(alignment: .bottom) {
            PageColumn()
                .safeAreaPadding(.bottom, barRoom)
            if model.showsLive, let session = model.recording {
                LivePage(session: session, tab: $liveTab, bottomRoom: 92)
                    .background(Theme.panel.ignoresSafeArea())
                    .toolbar { LiveToolbar(model: model, tab: $liveTab, title: compact || liveTab == .soFar ? nil : session.title) }
                    .transition(SlideOver())
                    .zIndex(1)
            }
            if !model.showsLive, barRoom > 0 {
                // The page fades out towards the bars, so they read over any text.
                LinearGradient(stops: [.init(color: Theme.panel.opacity(0), location: 0), .init(color: Theme.panel.opacity(0.92), location: 0.65), .init(color: Theme.panel, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: barRoom + 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            BottomBars { importing = true }
                .zIndex(2)
        }
        .environment(\.compactLayout, compact)
        // Not on screen: for the Window menu and Mission Control.
        .navigationTitle(model.openDetail?.meeting.title ?? (model.section == .people ? AppModel.Section.people.title : String(localized: "Heute")))
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .animation(.spring(response: 0.46, dampingFraction: 0.9), value: model.showsLive)
        .animation(.spring(response: 0.4, dampingFraction: 0.84), value: model.isRecording)
        .animation(PageColumn.slide, value: model.openDetail != nil)
        .fileImporter(isPresented: $importing, allowedContentTypes: AppModel.importableTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importAudio(urls) }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 620 } action: { compact = $0 }
        .onChange(of: model.showsLive) { _, shows in if shows { liveTab = .words } }
        .overlay { OverlayHost() }
        .overlay(alignment: .bottomTrailing) {
            ToastStack().padding(compact ? 12 : 20).padding(.bottom, barRoom)
        }
        .sheet(item: sheet) { request in
            switch request {
            case .naming(let meetingId):
                VoicesFlow(meetingId: meetingId, start: .next)
            case .joining(let meetingId):
                JoinMeetingsSheet(meetingId: meetingId)
            }
        }
    }

    /// What the bars at the bottom cover of the page.
    private var barRoom: CGFloat {
        if compact { return 138 }
        return model.isRecording || model.openDetail == nil ? 86 : 0
    }

    /// Naming voices or joining meetings, as a sheet on the window, while the overlay asks for it. The voices of the
    /// meeting on screen are named where they are, in a popover on its page.
    private var sheet: Binding<SheetRequest?> {
        Binding {
            switch model.overlay {
            case .naming(let meetingId): model.namesOnPage ? nil : .naming(meetingId)
            case .joining(let meetingId): .joining(meetingId)
            case .palette, nil: nil
            }
        } set: { request in
            guard request == nil else { return }
            switch model.overlay {
            case .naming: if !model.namesOnPage { model.overlay = nil }
            case .joining: model.overlay = nil
            case .palette, nil: break
            }
        }
    }
}

extension AppModel {
    /// The meeting on screen, over the page it was opened from.
    var openDetail: MeetingDetail? {
        guard section == .meetings, let detail, detail.meeting.id == selectedMeetingId else { return nil }
        return detail
    }

    /// Whether the voices being named are those of the meeting on screen.
    var namesOnPage: Bool {
        guard case .naming(let meetingId?) = overlay else { return false }
        return section == .meetings && selectedMeetingId == meetingId && !showsLive
    }
}

enum SheetRequest: Identifiable {
    case naming(String?)
    case joining(String)

    var id: String {
        switch self {
        case .naming(let meetingId): "naming-\(meetingId ?? "")"
        case .joining(let meetingId): "joining-\(meetingId)"
        }
    }
}

/// Up from the bottom edge over the whole window, round at the top while it moves, as Music's player opens.
private struct SlideOver: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .mask { UnevenRoundedRectangle(topLeadingRadius: phase.isIdentity ? 0 : 40, topTrailingRadius: phase.isIdentity ? 0 : 40, style: .continuous).ignoresSafeArea() }
            .shadow(color: .black.opacity(phase.isIdentity ? 0 : 0.25), radius: 30)
            .visualEffect { view, geometry in view.offset(y: phase.isIdentity ? 0 : geometry.size.height + 80) }
    }
}

/// The page on screen, and over it the meeting that was opened from it. A meeting comes in from the right while the
/// page below moves aside a little and darkens, and goes back the same way, as screens do on the iPhone. The page stays
/// where it is underneath, scrolled as it was.
private struct PageColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let slide = Animation.spring(duration: 0.44, bounce: 0)

    var body: some View {
        let detail = model.openDetail
        let covered = detail != nil
        ZStack {
            Group {
                switch model.section == .meetings && model.selectedMeetingId != nil ? model.backSection ?? .meetings : model.section {
                case .meetings: HomeView()
                case .people: PeopleView()
                }
            }
            .modifier(PageGround())
            .overlay { Color.black.opacity(covered ? 0.07 : 0).ignoresSafeArea().allowsHitTesting(false) }
            .visualEffect { [reduceMotion] view, geometry in view.offset(x: covered && !reduceMotion ? -geometry.size.width * 0.25 : 0) }
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            if let detail {
                // From one meeting to the next the page changes at once; only opening and closing slides.
                ZStack {
                    MeetingDetailView(detail: detail)
                        .id(detail.meeting.id)
                        .transition(.identity)
                }
                .modifier(PageGround())
                .transition(SlideFromSide(fades: reduceMotion))
                .zIndex(1)
            }
        }
        .foregroundStyle(Theme.text)
    }
}

/// A page's own ground, so one can lie on another. It fades out towards the buttons in the toolbar, as it does towards
/// the bars at the bottom.
private struct PageGround: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel.ignoresSafeArea())
            .overlay(alignment: .top) {
                LinearGradient(stops: [.init(color: Theme.panel, location: 0), .init(color: Theme.panel.opacity(0.9), location: 0.6), .init(color: Theme.panel.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 66)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            }
    }
}

/// In from the right edge, with a soft shadow on the page below while it moves.
private struct SlideFromSide: Transition {
    /// Where motion is reduced: no way, only a fade.
    var fades: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .shadow(color: .black.opacity(phase.isIdentity || fades ? 0 : 0.22), radius: 24)
            .opacity(fades && !phase.isIdentity ? 0 : 1)
            .visualEffect { [fades] view, geometry in view.offset(x: phase.isIdentity || fades ? 0 : geometry.size.width + 40) }
    }
}

/// Over the live page: the button that closes it, its title, and what it shows.
private struct LiveToolbar: ToolbarContent {
    let model: AppModel
    @Binding var tab: LiveTab
    var title: String?

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.showsLive = false } label: {
                Label("Schließen", systemImage: "xmark")
            }
            .keyboardShortcut(.cancelAction)
            .help(String(localized: "Schließen, die Aufnahme läuft weiter (Esc)", comment: "tooltip: button that closes the live page"))
        }
        if let title {
            ToolbarItem(placement: .navigation) {
                Text(title).font(.uiSemibold).lineLimit(1).padding(.horizontal, 6)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItem(placement: .principal) { LiveTabPicker(tab: $tab) }
    }
}

/// From a page back to the one before.
struct BackToolbarItem: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.goBack() } label: {
                Label("Zurück", systemImage: "chevron.left")
            }
            .help("Zurück (Esc)")
        }
    }
}

/// At the top right of the pages with tabs: the user's own circle, which leads to the settings, as in the App Store.
struct ProfileToolbarItem: ToolbarContent {
    let model: AppModel
    var open: () -> Void

    var body: some ToolbarContent {
        ToolbarItem {
            // A plain view: the toolbar draws a button with a label of its own as an icon only.
            ProfilePicture(size: 30)
                .environment(model)
                .contentShape(Circle())
                .onTapGesture(perform: open)
                .help("Einstellungen")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Einstellungen")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open() }
                .debugFrame("profile")
                // As far from the edge as the toolbar's own buttons.
                .padding(.trailing, 8)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

// MARK: - The bars at the bottom

/// What floats over the pages, as on the iPhone: the tabs, the recording (running, or the button that starts one) and
/// the search. Over a meeting in a wide window only a running recording stays.
private struct BottomBars: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    var importFiles: () -> Void

    private var showsTabs: Bool { !model.showsLive && (compact || model.openDetail == nil) }

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if showsTabs, !compact {
                TabPill(isWide: true).transition(Self.away)
            }
            if let session = model.recording {
                RecordingControls(session: session, isOpen: model.showsLive) { model.showsLive = true }
                    .padding(.horizontal, 12)
                    .frame(height: model.showsLive ? 60 : 54)
                    .frame(maxWidth: model.showsLive ? 600 : 480)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .transition(Self.away)
            } else if showsTabs {
                // On the start page the box says which meeting comes next.
                StartRecordingControl(namesMeeting: model.section != .meetings || model.openDetail != nil, importFiles: importFiles)
                    .frame(height: 54)
                    .frame(maxWidth: compact ? .infinity : 260)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .transition(Self.away)
            }
            if showsTabs {
                if compact {
                    HStack(spacing: 8) {
                        TabPill()
                        SearchButton()
                    }
                    .transition(Self.away)
                } else {
                    SearchButton().transition(Self.away)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, compact ? 14 : 24)
        .padding(.bottom, compact ? 12 : 18)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: compact)
    }

    private static let away = AnyTransition.move(edge: .bottom).combined(with: .opacity)
}

/// Opens the palette, which finds meetings, people and lines.
private struct SearchButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.overlay = model.overlay == .palette ? nil : .palette } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 54, height: 54)
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .glassEffect(.regular.interactive(), in: Circle())
        .help("Suchen (⌘K)")
        .accessibilityLabel("Suchen")
        .debugFrame("tab.search")
    }
}

/// The tabs: the iPhone's tab bar in a window as narrow as one, icon and word side by side in a wide one.
private struct TabPill: View {
    @Environment(AppModel.self) private var model
    var isWide = false
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            tab(String(localized: "Heute"), "waveform", .meetings)
            tab(AppModel.Section.people.title, "person.2", .people)
        }
        .padding(4)
        .glassEffect(.regular, in: Capsule())
    }

    private func tab(_ title: String, _ symbol: String, _ section: AppModel.Section) -> some View {
        let selected = model.section == section
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(spacing: 3))
        return Button { model.show(section) } label: {
            layout {
                Image(systemName: symbol).font(.system(size: isWide ? 14 : 16, weight: .medium)).frame(height: 19)
                Text(title).font(.system(size: isWide ? 13 : 10.5, weight: selected ? .semibold : .medium)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(selected ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, isWide ? 14 : 0)
            .frame(maxWidth: isWide ? nil : .infinity)
            .frame(height: 46)
            .background {
                if selected {
                    Capsule().fill(Theme.text.opacity(0.09)).matchedGeometryEffect(id: "tab", in: selection)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PlainPressStyle())
        .animation(Theme.spring, value: model.section)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .debugFrame("tab.\(section)")
    }
}

/// The dimmed backdrop and the command palette.
struct OverlayHost: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack(alignment: .top) {
            if model.overlay == .palette {
                Theme.scrim
                    .ignoresSafeArea()
                    .onTapGesture { model.overlay = nil }
                    .transition(.opacity)
                CommandPalette()
                    .padding(.horizontal, 12)
                    .padding(.top, 60)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)).combined(with: .offset(y: -6)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Theme.overlay, value: model.overlay)
    }
}

struct ToastStack: View {
    @Environment(AppModel.self) private var model

    /// The toasts, but not "2 voices without a name" for the meeting on screen: the line under its title says so already.
    private var toasts: [AppModel.Toast] {
        model.toasts.filter { toast in
            guard case .nameVoices(let meetingId)? = toast.action else { return true }
            return !(model.section == .meetings && model.selectedMeetingId == meetingId)
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            ForEach(toasts) { toast in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle" : "checkmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(toast.isError ? Theme.warning : Theme.accent)
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(toast.title).font(.uiSemibold)
                        if !toast.message.isEmpty {
                            Text(toast.message)
                                .font(.small)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    if let action = toast.action {
                        Button(action.title) {
                            model.dismissToast(toast.id)
                            model.perform(action)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .fixedSize()
                    }
                    IconButton(systemName: "xmark", label: String(localized: "Schließen"), size: 20) { model.dismissToast(toast.id) }
                }
                .foregroundStyle(Theme.text)
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .frame(maxWidth: 360, alignment: .leading)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity.combined(with: .scale(scale: 0.96))))
            }
        }
        .animation(Theme.overlay, value: model.toasts)
    }
}
#endif
