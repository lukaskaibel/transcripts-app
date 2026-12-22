import SwiftUI

// What the panels about voices share: naming a voice, and saying who said a passage.

/// The form of a panel about voices: a popover on the Mac; on iPhone and iPad a sheet as tall as what it asks, so the
/// meeting stays in view above it. Finding a person takes the screen.
struct FlowPanel: ViewModifier {
    /// A list of people to search, which scrolls by itself.
    var isLarge = false
    /// On the Mac; more for a panel with lists.
    var width: CGFloat = 350
    #if os(iOS)
    @State private var height: CGFloat = 360
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        Group {
            if isLarge {
                inset(content).frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    inset(content).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(idealWidth: 390, idealHeight: isLarge ? 560 : height)
        .presentationDetents(isLarge ? [.large] : [.height(height), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.panel)
        #else
        inset(content)
        #endif
    }

    private func inset(_ content: Content) -> some View {
        content
            .padding(Platform.isMobile ? 20 : 18)
            #if os(macOS)
            .frame(width: width)
            #else
            .padding(.top, 6)
            #endif
            .font(.ui)
            .foregroundStyle(Theme.text)
    }
}

/// One of the answers under a question, a capsule as wide as the others beside it; the one the app expects is filled.
struct AnswerButton: View {
    var title: String
    var id: String
    var isMain = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font((Platform.isMobile ? Font.callout : .system(size: 13.5)).weight(isMain ? .semibold : .medium))
                .foregroundStyle(isMain ? Theme.onColor : Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .frame(height: Platform.isMobile ? 50 : 34)
                .background(Capsule().fill(isMain ? Theme.accentFill : Theme.text.opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityIdentifier(id)
        .debugFrame(id)
    }
}

/// The end of a panel's questions.
struct FlowDone: View {
    var title: String
    var message: String
    var close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.text)
            Text(title).font(Platform.isMobile ? .headline : .system(size: 15, weight: .semibold))
            Text(message).font(Platform.isMobile ? .subheadline : .ui).foregroundStyle(Theme.textSecondary)
            Button("Fertig", action: close)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
                .accessibilityIdentifier("voices.done")
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
    }
}

/// A piece of a meeting to listen to: the button, the sound, and the words.
struct SampleBox: View {
    @Environment(AppModel.self) private var model
    var meetingId: String
    var channel: Channel
    var range: ClosedRange<Double>?
    var quotes: [String]
    var isPlaying: Bool
    var play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button(action: play) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: Platform.isMobile ? 16 : 13))
                        .foregroundStyle(Theme.onColor)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Platform.isMobile ? 44 : 34, height: Platform.isMobile ? 44 : 34)
                        .background(Circle().fill(Theme.accentFill))
                }
                .buttonStyle(PlainPressStyle())
                .help("Stimmprobe anhören (Leertaste)")
                .accessibilityLabel("Stimmprobe anhören")
                .disabled(range == nil || !AudioArchiver.hasAudio(meetingId: meetingId))
                if let range {
                    SampleWaveform(meetingId: meetingId, channel: channel, range: range, progress: progress(in: range))
                    Text(TimeFormat.clock(range.upperBound - range.lowerBound)).font(.small).monospacedDigit().foregroundStyle(Theme.textSecondary)
                } else {
                    Spacer(minLength: 0)
                }
            }
            ForEach(quotes, id: \.self) { quote in
                Text(Strings.quote(quote))
                    .font(Platform.isMobile ? .body : .system(size: 14))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.text.opacity(0.06)))
    }

    /// How much of it has played.
    private func progress(in range: ClosedRange<Double>) -> Double {
        guard isPlaying, range.upperBound > range.lowerBound else { return 0 }
        return min(max((model.player.currentTime - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }
}

/// A voice sample drawn as its sound; what has played is dark.
struct SampleWaveform: View {
    var meetingId: String
    var channel: Channel
    var range: ClosedRange<Double>
    var progress: Double
    @State private var levels: [Float] = []

    private nonisolated static let bars = 42

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(Self.bars)
            for index in 0..<Self.bars {
                let level = levels.indices.contains(index) ? CGFloat(levels[index]) : 0
                let height = max(2.5, size.height * level)
                let bar = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: min(2.5, step * 0.6), height: height)
                let played = Double(index) < progress * Double(Self.bars)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(Theme.text.opacity(played ? 1 : 0.35)))
            }
        }
        .frame(height: 26)
        .animation(.easeOut(duration: 0.1), value: progress)
        .accessibilityHidden(true)
        .task(id: "\(meetingId)\(range.lowerBound)") {
            let (meetingId, channel, range) = (meetingId, channel, range)
            levels = await Task.detached(priority: .userInitiated) { Self.measure(meetingId, channel, range) }.value
        }
    }

    /// The loudness of each bar's stretch between 0 (quiet) and 1 (the loudest of the sample).
    private nonisolated static func measure(_ meetingId: String, _ channel: Channel, _ range: ClosedRange<Double>) -> [Float] {
        guard let file = AppPaths.playbackAudio(for: meetingId, channel: channel) ?? AppPaths.existingImport(for: meetingId),
              let levels = AudibleSpan.levels(of: range, in: file), !levels.isEmpty, let loudest = levels.max() else { return [] }
        return (0..<bars).map { bar in
            let from = bar * levels.count / bars, to = max(from + 1, (bar + 1) * levels.count / bars)
            let peak = levels[from..<min(to, levels.count)].max() ?? -90
            return min(max((peak - loudest + 36) / 36, 0.08), 1)
        }
    }
}
