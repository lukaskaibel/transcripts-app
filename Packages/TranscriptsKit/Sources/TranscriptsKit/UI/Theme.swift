import SwiftUI

/// Design tokens, the same as in Notebook: the system's own page and window colours, and greys that sit on them.
/// Every colour has a light and a dark value.
enum Theme {
    #if os(macOS)
    /// The page a meeting is read on: the system's text background, white or dark grey.
    static let panel = Color(nsColor: .textBackgroundColor)
    #else
    static let panel = Color(uiColor: .systemBackground)
    #endif
    static let panelBorder = Color(light: 0xE3E4E8, dark: 0x343437)
    static let groupHeader = Color(light: 0xF5F5F7, dark: 0x2A2A2D)
    static let rowSeparator = Color(light: 0xECECEE, dark: 0x323235)

    static let card = Color(light: 0xFFFFFF, dark: 0x262628)
    static let cardBorder = Color(light: 0xE6E7EB, dark: 0x343437)
    /// Behind a suggestion on the page, as Mail shows one: a quiet grey, no border.
    static let suggestion = Color(light: 0xF2F2F7, dark: 0x2C2C2E)

    static let hover = Color(light: 0xE8E9ED, dark: 0x2A2A2D)
    static let selected = Color(light: 0xE3E4E8, dark: 0x303033)
    static let control = Color(light: 0xE7E8EC, dark: 0x2A2A2D)
    static let controlActive = Color(light: 0xDFE0E5, dark: 0x38383B)
    static let chipBorder = Color(light: 0xDCDDE2, dark: 0x3A3A3D)
    /// Behind a line that was looked for, and the words found in it: a marker pen's yellow.
    static let selectionFill = Color(light: 0xFFF3C4, dark: 0x4A4020)

    static let popover = Color(light: 0xFFFFFF, dark: 0x2A2A2C)
    static let popoverBorder = Color(light: 0xDDDEE3, dark: 0x3A3A3D)
    static let popoverSelected = Color(light: 0xEEEFF2, dark: 0x38383B)
    /// The row the keyboard is on, in a list inside a popover.
    static let popoverActiveRow = Color(light: 0xF7F8FA, dark: 0x323235)
    static let keycapBorder = Color(light: 0xD0D2D8, dark: 0x4A4A4E)
    /// Behind a small icon or avatar under the pointer.
    static let noticeFill = Color(light: 0xFBF6EC, dark: 0x2A2216)
    static let noticeText = Color(light: 0x7A4E0E, dark: 0xE5C48B)

    static let text = Color(light: 0x1A1B1E, dark: 0xE8E9EB)
    static let textSecondary = Color(light: 0x5F636B, dark: 0x9A9FA8)
    static let textTertiary = Color(light: 0x696D76, dark: 0x7C818A)
    static let textBody = Color(light: 0x2E3035, dark: 0xC9CCD1)

    /// Ink: what can be clicked is as dark as the text (or as light, at night). The one colour in the app is the red of
    /// a recording.
    static let accent = Color(light: 0x1A1B1E, dark: 0xE8E9EB)
    /// Behind a prominent button's label, which is written in `onColor`.
    static let accentFill = Color(light: 0x1A1B1E, dark: 0xE8E9EB)
    static let positive = Color(light: 0x2F9B67, dark: 0x4CB782)
    static let warning = Color(light: 0xB8791C, dark: 0xE5A84B)
    static let recording = Color(light: 0xD64545, dark: 0xEB6A6A)
    /// The stop button: dark enough for white text in both appearances.
    static let recordingFill = Color(hex: 0xC93C3C)
    static let barOff = Color(light: 0xD5D7DC, dark: 0x3A3E46)
    static let segmentActive = Color(light: 0xFFFFFF, dark: 0x3A3A3D)
    static let onColor = Color(light: 0xFFFFFF, dark: 0x111214)
    static let scrim = Color(light: 0x14161A, dark: 0x000000).opacity(0.4)
    static let shadow = Color(platformColor: .dynamic { isDark in
        PlatformColor.black.withAlphaComponent(isDark ? 0.5 : 0.16)
    })

    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.82)
    static let quick = Animation.easeOut(duration: 0.14)
    static let overlay = Animation.spring(response: 0.26, dampingFraction: 0.86)

    static let headerHeight: CGFloat = 44
    static let rowHeight: CGFloat = 38

    static let avatarPalette: [Color] = [
        Color(hex: 0x8F96F2), Color(hex: 0x4CB782), Color(hex: 0xE5A84B),
        Color(hex: 0x5AB0D8), Color(hex: 0xD98BC4), Color(hex: 0xC792EA),
    ]
    static let meColor = Color(hex: 0xB4B8C0)
    /// Lines in question while reviewing a voice, one colour for each group of them: dark enough on a white page for
    /// bold text, bright on a dark one.
    static let doubtColors: [Color] = [
        Color(light: 0xC2620A, dark: 0xF2A14A),
        Color(light: 0x0F8577, dark: 0x4FD1BE),
        Color(light: 0xC23B7A, dark: 0xF27DB4),
        Color(light: 0x6E4BD8, dark: 0xB59BFF),
    ]
    /// Lines the app moved to a speaker.
    static let movedColor = Color(light: 0x2C6FD1, dark: 0x6FA8FF)

    static func color(for name: String) -> Color {
        let hash = name.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return avatarPalette[hash % avatarPalette.count]
    }

    /// A person's own quiet colour, the same wherever they appear: a pale ground and letters of the same hue, dark
    /// enough to read.
    @MainActor
    static func tint(for name: String) -> (ground: Color, ink: Color) {
        let name = name.lowercased()
        // FNV-1a, for someone who is only in the calendar: names that differ in a letter still land far apart.
        let index = tintOfPerson[name] ?? Int(name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } % UInt32(personTints.count))
        return personTints[index]
    }

    /// Hands the known people their colours in the order they were met, so that the first dozen all differ and nobody's
    /// changes when someone new comes.
    @MainActor
    static func assignTints(to people: [Person]) {
        let known = people.filter { !$0.isMe }.sorted { ($0.createdAt, $0.name) < ($1.createdAt, $1.name) }
        tintOfPerson = Dictionary(known.enumerated().map { ($1.name.lowercased(), $0 % personTints.count) }, uniquingKeysWith: { first, _ in first })
    }

    @MainActor private static var tintOfPerson: [String: Int] = [:]

    private static let personTints: [(ground: Color, ink: Color)] = [
        (Color(light: 0xD9E5F8, dark: 0x263A57), Color(light: 0x2F5591, dark: 0xA9C6F2)),
        (Color(light: 0xD8ECDC, dark: 0x24412F), Color(light: 0x2C6A42, dark: 0x9FD6B0)),
        (Color(light: 0xF6E7C8, dark: 0x4A3A1B), Color(light: 0x80590F, dark: 0xE9C980)),
        (Color(light: 0xF8DADF, dark: 0x51292F), Color(light: 0x9A3549, dark: 0xF0AEB9)),
        (Color(light: 0xE5DDF7, dark: 0x3A2F58), Color(light: 0x5D439C, dark: 0xC9B8F2)),
        (Color(light: 0xD2ECEB, dark: 0x1F4242), Color(light: 0x1E6967, dark: 0x93D5D2)),
        (Color(light: 0xFADECB, dark: 0x53321E), Color(light: 0x97481A, dark: 0xF2B891)),
        (Color(light: 0xF2DBEE, dark: 0x4A2B46), Color(light: 0x8A3B7D, dark: 0xE6AEDC)),
        (Color(light: 0xE6EBCB, dark: 0x3B421E), Color(light: 0x5B6716, dark: 0xCDD88C)),
        (Color(light: 0xD5E6F0, dark: 0x1F3C4B), Color(light: 0x1F617F, dark: 0x92CBE6)),
        (Color(light: 0xEADFD3, dark: 0x41352A), Color(light: 0x735238, dark: 0xDCC1A6)),
    ]
}

extension Color {
    /// A colour that follows the window's appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(platformColor: .dynamic { isDark in PlatformColor(hex: isDark ? dark : light) })
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension Font {
    #if os(macOS)
    static let ui = Font.system(size: 13)
    static let uiMedium = Font.system(size: 13, weight: .medium)
    static let uiSemibold = Font.system(size: 13, weight: .semibold)
    static let small = Font.system(size: 12)
    static let smallMedium = Font.system(size: 12, weight: .medium)
    static let smallSemibold = Font.system(size: 12, weight: .semibold)
    static let tiny = Font.system(size: 11)
    static let tinySemibold = Font.system(size: 11, weight: .semibold)
    static let reading = Font.system(size: 15)
    static let pageTitle = Font.system(size: 28, weight: .bold)
    /// A heading on the page, as a note's heading in Notebook.
    static let pageHeading = Font.system(size: 19, weight: .bold)
    /// The live transcript, a little larger than a meeting's.
    static let live = Font.system(size: 17)
    #else
    // On iPhone and iPad the same roles follow the reader's text size, as in Issues for GitHub.
    static let ui = Font.callout
    static let uiMedium = Font.callout.weight(.medium)
    static let uiSemibold = Font.callout.weight(.semibold)
    static let small = Font.footnote
    static let smallMedium = Font.footnote.weight(.medium)
    static let smallSemibold = Font.footnote.weight(.semibold)
    static let tiny = Font.caption
    static let tinySemibold = Font.caption.weight(.semibold)
    static let reading = Font.body
    static let pageTitle = Font.title.bold()
    static let pageHeading = Font.title3.bold()
    static let live = Font.title3
    #endif
}

/// A button that looks like plain content and dims slightly while pressed.
struct PlainPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Background that lights up on hover, used for rows, toolbar buttons and menu rows.
struct HoverFill: ViewModifier {
    var active = false
    var radius: CGFloat = 6
    var fill = Theme.hover
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(active || hovering ? fill : .clear)
            )
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
    }
}

extension View {
    func hoverFill(active: Bool = false, radius: CGFloat = 6, fill: Color = Theme.hover) -> some View {
        modifier(HoverFill(active: active, radius: radius, fill: fill))
    }

    func cardStyle(radius: CGFloat = 10) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

/// Sizes of the app's buttons: compact for a pointer on the Mac, big enough for a finger on iPhone and iPad.
enum ButtonMetrics {
    #if os(macOS)
    static let height: CGFloat = 26
    static let radius: CGFloat = 6
    static let padding: CGFloat = 12
    static let font = Font.system(size: 12, weight: .semibold)
    static let secondaryFont = Font.small
    #else
    static let height: CGFloat = 36
    static let radius: CGFloat = 10
    static let padding: CGFloat = 14
    static let font = Font.subheadline.weight(.semibold)
    static let secondaryFont = Font.subheadline.weight(.medium)
    #endif
}

/// The app's buttons are capsules, as the system's are since macOS 26 and iOS 26.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ButtonMetrics.font)
            .foregroundStyle(Theme.onColor)
            .padding(.horizontal, ButtonMetrics.padding)
            .frame(minHeight: ButtonMetrics.height)
            .background(Capsule().fill(Theme.accentFill))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ButtonMetrics.secondaryFont)
            .foregroundStyle(Theme.textBody)
            .padding(.horizontal, ButtonMetrics.padding - 2)
            .frame(minHeight: ButtonMetrics.height)
            .background(Capsule().fill(configuration.isPressed ? Theme.controlActive : Theme.control))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

/// The red buttons that start and end a recording. The system's prominent button turns grey in a window that isn't in
/// front, and during a call this one seldom is; a recording's button stays red.
struct RecordingButtonStyle: ButtonStyle {
    var height: CGFloat = ButtonMetrics.height + 2
    /// As wide as it is high, for a symbol alone.
    var isRound = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Platform.isMobile ? .callout.weight(.semibold) : .system(size: height > 30 ? 14 : 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, isRound ? 0 : height * 0.46)
            .frame(minWidth: height, minHeight: height)
            .background(Capsule().fill(Theme.recordingFill))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}
