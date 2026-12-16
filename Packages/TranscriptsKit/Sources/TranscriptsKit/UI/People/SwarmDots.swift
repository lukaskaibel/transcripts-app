import QuartzCore
import SwiftUI

/// The dots of the voice map: they fly out of their circle when the page opens and then float about their places.
///
/// Core Animation moves them, as it does the bars of a recording, so the app has nothing to do while they float.
struct SwarmDots {
    struct Item {
        var swarm: VoiceSwarms.Swarm
        var color: Color
    }

    var swarms: [Item]
    /// The swarm that stands out; the others step back.
    var focus: String?
    /// They just stand there (Reduce Motion).
    var isStill: Bool

    /// How much wider a swarm is while it stands out.
    static let spread: CGFloat = 1.12
}

@MainActor
private final class SwarmTrack {
    let root = CALayer()

    private struct Group {
        var swarm: VoiceSwarms.Swarm
        var layer: CALayer
    }

    private var groups: [String: Group] = [:]
    private var focus: String?

    func show(_ items: [(swarm: VoiceSwarms.Swarm, color: CGColor)], focus: String?, isStill: Bool) {
        let isFirst = groups.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ids = Set(items.map(\.swarm.id))
        for (id, group) in groups where !ids.contains(id) {
            group.layer.removeFromSuperlayer()
            groups[id] = nil
        }
        for (swarm, color) in items {
            let known = groups[swarm.id]
            let layer = known?.layer ?? CALayer()
            layer.position = swarm.center
            if known?.swarm.dots != swarm.dots {
                layer.sublayers?.forEach { $0.removeFromSuperlayer() }
                for (index, dot) in swarm.dots.enumerated() {
                    let drop = Self.layer(for: dot)
                    layer.addSublayer(drop)
                    // Only new ones fly; while the window changes its width they are just somewhere else.
                    if known == nil { enter(drop, dot, after: (isFirst ? swarm.delay : 0) + 0.1 + Double(index) * 0.012, isStill: isStill) }
                    if !isStill { float(drop, seed: index + Int(swarm.center.x)) }
                }
            }
            layer.sublayers?.forEach { $0.backgroundColor = color }
            if known == nil { root.addSublayer(layer) }
            groups[swarm.id] = Group(swarm: swarm, layer: layer)
        }
        CATransaction.commit()
        stepForward(focus)
    }

    private func stepForward(_ focus: String?) {
        guard focus != self.focus else { return }
        self.focus = focus
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (id, group) in groups {
            group.layer.opacity = focus == nil || focus == id ? 1 : 0.22
            let scale = focus == id ? SwarmDots.spread : 1
            group.layer.transform = CATransform3DMakeScale(scale, scale, 1)
        }
        CATransaction.commit()
    }

    private static func layer(for dot: VoiceSwarms.Dot) -> CALayer {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: dot.radius * 2, height: dot.radius * 2)
        layer.cornerRadius = dot.radius
        layer.position = dot.offset
        layer.opacity = Float(dot.opacity)
        return layer
    }

    /// Out of the circle's middle to its place.
    private func enter(_ layer: CALayer, _ dot: VoiceSwarms.Dot, after delay: Double, isStill: Bool) {
        let now = CACurrentMediaTime()
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.duration = 0.3
        appear.beginTime = now + delay
        appear.fillMode = .backwards
        layer.add(appear, forKey: "appear")
        guard !isStill else { return }
        let fly = CASpringAnimation(perceptualDuration: 0.75, bounce: 0.22)
        fly.keyPath = "transform.translation"
        fly.fromValue = CGSize(width: -dot.offset.x, height: -dot.offset.y)
        fly.toValue = CGSize.zero
        fly.duration = fly.settlingDuration
        fly.beginTime = now + delay
        fly.fillMode = .backwards
        layer.add(fly, forKey: "fly")
    }

    /// Slowly to and fro around its place, each dot its own way.
    private func float(_ layer: CALayer, seed: Int) {
        let angle = Double(seed) * 2.4
        for (key, reach) in [("position.x", 2.2 * cos(angle)), ("position.y", 2.2 * sin(angle))] {
            let float = CABasicAnimation(keyPath: key)
            float.fromValue = -reach
            float.toValue = reach
            float.isAdditive = true
            float.duration = 3.4 + Double(seed % 7) * 0.45 + (key == "position.y" ? 0.8 : 0)
            float.timeOffset = float.duration * Double(seed % 5) / 5
            float.autoreverses = true
            float.repeatCount = .infinity
            float.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // Still there when the app comes back from the background.
            float.isRemovedOnCompletion = false
            // So slow a movement needs no more.
            float.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
            layer.add(float, forKey: key)
        }
    }
}

#if os(macOS)
import AppKit

extension SwarmDots: NSViewRepresentable {
    func makeNSView(context: Context) -> DotsView { DotsView() }

    func updateNSView(_ view: DotsView, context: Context) { view.dots = self }

    final class DotsView: NSView {
        private let track = SwarmTrack()
        var dots: SwarmDots? { didSet { show() } }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(track.root)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used") }

        override var isFlipped: Bool { true }

        /// The pointer goes to the map behind.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            show()
        }

        private func show() {
            guard let dots else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                track.show(dots.swarms.map { ($0.swarm, NSColor($0.color).cgColor) }, focus: dots.focus, isStill: dots.isStill)
            }
        }
    }
}
#else
import UIKit

extension SwarmDots: UIViewRepresentable {
    func makeUIView(context: Context) -> DotsView { DotsView() }

    func updateUIView(_ view: DotsView, context: Context) { view.dots = self }

    final class DotsView: UIView {
        private let track = SwarmTrack()
        var dots: SwarmDots? { didSet { show() } }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            layer.addSublayer(track.root)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: DotsView, _) in view.show() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used") }

        private func show() {
            guard let dots else { return }
            track.show(dots.swarms.map { ($0.swarm, UIColor($0.color).resolvedColor(with: traitCollection).cgColor) }, focus: dots.focus, isStill: dots.isStill)
        }
    }
}
#endif
