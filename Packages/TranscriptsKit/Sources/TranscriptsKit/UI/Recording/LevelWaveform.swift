import QuartzCore
import SwiftUI

/// The sound of the last seconds as bars that run from right to left, as Voice Memos draws a recording. It fills the
/// width it gets, the newest bar at the right.
///
/// Core Animation moves the bars, not SwiftUI: they glide at the screen's full rate even while the app is busy writing
/// down what is said. All the app does is add a bar ten times a second.
struct LevelWaveform: View {
    /// The loudness now, between 0 and 1.
    var level: @MainActor () -> Float
    var height: CGFloat = 40
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2
    /// Off while paused: the bars stand still.
    var running = true

    var body: some View {
        WaveformStrip(level: level, barWidth: barWidth, spacing: spacing, running: running)
            .frame(height: height)
            .mask(LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.75), location: 0.4), .init(color: .black, location: 1)], startPoint: .leading, endPoint: .trailing))
            .accessibilityHidden(true)
    }
}

/// The moving bars. Each has its place on a strip that slides to the left at an even speed; a new one goes to the
/// strip's end just as that comes in at the right edge.
@MainActor
private final class WaveformTrack {
    /// Cuts off what is outside the view.
    let root = CALayer()
    /// Stands at the right edge, so the bars keep their place there when the width changes.
    private let edge = CALayer()
    private let strip = CALayer()
    private var bars: [(index: Int, layer: CALayer)] = []
    /// When the strip's bar 0 came in.
    private var epoch = CACurrentMediaTime()
    private var next = 0
    private var stoppedAt: CFTimeInterval?
    private var timer: Timer?
    private var last: CGFloat = 0

    var level: @MainActor () -> Float = { 0 }
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2
    var color: CGColor? {
        didSet { withoutActions { for bar in bars { bar.layer.backgroundColor = color } } }
    }

    /// Seconds from one bar to the next.
    private static let step = 0.1
    /// The strip starts over after so many bars, before its way gets too long to place it exactly.
    private static let turn = 1200

    private var pitch: CGFloat { barWidth + spacing }

    init() {
        root.masksToBounds = true
        root.addSublayer(edge)
        edge.addSublayer(strip)
        stoppedAt = epoch
    }

    func layout(_ bounds: CGRect) {
        withoutActions {
            root.frame = bounds
            edge.position = CGPoint(x: bounds.width, y: bounds.height / 2)
        }
    }

    func run(_ running: Bool) {
        let now = CACurrentMediaTime()
        if running, let stoppedAt {
            epoch += now - stoppedAt
            self.stoppedAt = nil
            slide(from: now)
            let timer = Timer(timeInterval: Self.step / 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.01
            // Also while a list scrolls or a menu is open.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !running, stoppedAt == nil {
            stoppedAt = now
            timer?.invalidate()
            timer = nil
            withoutActions {
                strip.removeAllAnimations()
                strip.position.x = -distance(at: now)
            }
        }
    }

    private func distance(at time: CFTimeInterval) -> CGFloat { CGFloat((time - epoch) / Self.step) * pitch }

    private func slide(from now: CFTimeInterval) {
        let start = -distance(at: now), seconds = 600.0
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = start
        slide.toValue = start - CGFloat(seconds / Self.step) * pitch
        slide.duration = seconds
        slide.beginTime = strip.convertTime(now, from: nil)
        slide.timingFunction = CAMediaTimingFunction(name: .linear)
        // Back from the background, the strip is where it would have come to.
        slide.isRemovedOnCompletion = false
        slide.fillMode = .forwards
        withoutActions {
            strip.position.x = start
            strip.add(slide, forKey: "slide")
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let due = Int((now - epoch) / Self.step)
        // After a long nap there is nothing to show for the time in between.
        if due - next > 50 { next = due }
        guard due >= next else { return }
        while next <= due {
            add(next)
            next += 1
        }
        let width = edge.position.x
        while let first = bars.first, CGFloat(due - first.index) * pitch > width + 4 * pitch {
            first.layer.removeFromSuperlayer()
            bars.removeFirst()
        }
        if next > Self.turn { startOver(at: now) }
    }

    private func add(_ index: Int) {
        // A little of the bar before, so the outline flows.
        let value = 0.75 * CGFloat(min(max(level(), 0), 1)) + 0.25 * last
        last = value
        let height = max(barWidth, root.bounds.height * value)
        let bar = CALayer()
        bar.backgroundColor = color
        bar.cornerRadius = barWidth / 2
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: height)
        bar.position = CGPoint(x: CGFloat(index) * pitch, y: 0)
        let grow = CABasicAnimation(keyPath: "bounds.size.height")
        grow.fromValue = barWidth
        grow.duration = 0.22
        grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        withoutActions {
            strip.addSublayer(bar)
            bar.add(grow, forKey: "grow")
        }
        bars.append((index, bar))
    }

    /// Counts from zero again, with every bar staying where it is on screen.
    private func startOver(at now: CFTimeInterval) {
        guard let first = bars.first?.index, first > 0 else { return }
        withoutActions {
            for index in bars.indices {
                bars[index].index -= first
                bars[index].layer.position.x -= CGFloat(first) * pitch
            }
            next -= first
            epoch += Double(first) * Self.step
            slide(from: now)
        }
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

#if os(macOS)
import AppKit

private struct WaveformStrip: NSViewRepresentable {
    var level: @MainActor () -> Float
    var barWidth: CGFloat
    var spacing: CGFloat
    var running: Bool

    func makeNSView(context: Context) -> StripView { StripView() }

    func updateNSView(_ view: StripView, context: Context) {
        view.track.level = level
        view.track.barWidth = barWidth
        view.track.spacing = spacing
        view.track.run(running)
    }

    static func dismantleNSView(_ view: StripView, coordinator: ()) { view.track.run(false) }

    final class StripView: NSView {
        let track = WaveformTrack()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(track.root)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used") }

        /// A click goes to what is behind it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            track.layout(bounds)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            recolor()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            recolor()
        }

        private func recolor() {
            effectiveAppearance.performAsCurrentDrawingAppearance { track.color = NSColor(Theme.recording).cgColor }
        }
    }
}
#else
import UIKit

private struct WaveformStrip: UIViewRepresentable {
    var level: @MainActor () -> Float
    var barWidth: CGFloat
    var spacing: CGFloat
    var running: Bool

    func makeUIView(context: Context) -> StripView { StripView() }

    func updateUIView(_ view: StripView, context: Context) {
        view.track.level = level
        view.track.barWidth = barWidth
        view.track.spacing = spacing
        view.track.run(running)
    }

    static func dismantleUIView(_ view: StripView, coordinator: ()) { view.track.run(false) }

    final class StripView: UIView {
        let track = WaveformTrack()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            layer.addSublayer(track.root)
            recolor()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: StripView, _) in view.recolor() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            track.layout(bounds)
        }

        private func recolor() {
            track.color = UIColor(Theme.recording).resolvedColor(with: traitCollection).cgColor
        }
    }
}
#endif
