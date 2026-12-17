import QuartzCore
import SwiftUI

/// The dots of the voice map: they fly out of their circle when the page opens and then float about their places. Whoever
/// stands out has a soft cloud of their colour behind them, and the rest of their dots join when one goes closer.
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
    var zoom = SwarmZoom()
    /// They just stand there (Reduce Motion).
    var isStill: Bool

    /// How much wider a swarm is while it stands out.
    static let spread: CGFloat = 1.12
    /// Around the map, where the clouds fade out instead of ending.
    static let edge: CGFloat = 36
}

@MainActor
private final class SwarmTrack {
    let root = CALayer()

    init() { root.position = CGPoint(x: SwarmDots.edge, y: SwarmDots.edge) }

    private struct Group {
        var swarm: VoiceSwarms.Swarm
        var layer: CALayer
        var cloud: CAGradientLayer
        /// A few layers that drift, each with some of the dots, so that hundreds of dots are a handful of movements.
        var drifts: [CALayer]
        var dots: [CALayer]
    }

    private var groups: [String: Group] = [:]
    private var focus: String?
    private var zoom = SwarmZoom()

    private static let dotOpacity: Float = 0.42

    func show(_ items: [(swarm: VoiceSwarms.Swarm, color: CGColor)], focus: String?, zoom: SwarmZoom, isStill: Bool) {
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
            var group = known ?? newGroup(swarm, index: groups.count, isStill: isStill)
            group.layer.position = swarm.center
            if known?.swarm.dots != swarm.dots {
                group.dots.forEach { $0.removeFromSuperlayer() }
                group.dots = swarm.dots.enumerated().map { index, dot in
                    let drop = Self.layer(for: dot)
                    group.drifts[index % group.drifts.count].addSublayer(drop)
                    // Only new ones fly; while the window changes its width they are just somewhere else.
                    if known == nil, !dot.isExtra {
                        enter(drop, dot, after: (isFirst ? swarm.delay : 0) + 0.1 + Double(index % 40) * 0.008, isStill: isStill)
                    }
                    return drop
                }
                group.cloud.isHidden = swarm.dots.count < 3
                group.cloud.bounds = CGRect(x: 0, y: 0, width: swarm.reach * 3, height: swarm.reach * 3)
            }
            group.dots.forEach { $0.backgroundColor = color }
            group.cloud.colors = [0.2, 0.1, 0].map { color.copy(alpha: $0) ?? color }
            if known == nil {
                // Clouds lie under everyone's dots. All at once they would be a murk, so only one shows at a time.
                group.cloud.opacity = 0
                root.insertSublayer(group.cloud, at: 0)
                root.addSublayer(group.layer)
            }
            group.cloud.position = swarm.center
            group.swarm = swarm
            groups[swarm.id] = group
        }
        CATransaction.commit()
        stepForward(focus, zoom: zoom, isStill: isStill)
    }

    private func newGroup(_ swarm: VoiceSwarms.Swarm, index: Int, isStill: Bool) -> Group {
        let cloud = CAGradientLayer()
        cloud.type = .radial
        cloud.startPoint = CGPoint(x: 0.5, y: 0.5)
        cloud.endPoint = CGPoint(x: 1, y: 1)
        cloud.locations = [0, 0.5, 1]
        let layer = CALayer()
        let drifts = (0..<4).map { number in
            let drift = CALayer()
            layer.addSublayer(drift)
            if !isStill { float(drift, seed: index * 3 + number) }
            return drift
        }
        return Group(swarm: swarm, layer: layer, cloud: cloud, drifts: drifts, dots: [])
    }

    private func stepForward(_ focus: String?, zoom: SwarmZoom, isStill: Bool) {
        let zooms = zoom != self.zoom
        guard focus != self.focus || zooms else { return }
        let isClose = zoom != SwarmZoom()
        self.focus = focus
        CATransaction.begin()
        CATransaction.setAnimationDuration(zooms ? 0.35 : 0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (id, group) in groups {
            let isFocus = focus == id
            group.layer.opacity = focus == nil || isFocus ? 1 : isClose ? 0.14 : 0.22
            group.cloud.opacity = isFocus ? 1 : 0
            let scale = isFocus && !isClose ? SwarmDots.spread : 1
            group.layer.transform = CATransform3DMakeScale(scale, scale, 1)
            for (dot, layer) in zip(group.swarm.dots, group.dots) where dot.isExtra {
                layer.opacity = isFocus && isClose ? Self.dotOpacity : 0
            }
        }
        CATransaction.commit()
        guard zooms else { return }
        self.zoom = zoom
        let from = root.presentation()?.transform ?? root.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.transform = CATransform3DScale(CATransform3DMakeTranslation(zoom.shift.width, zoom.shift.height, 0), zoom.scale, zoom.scale, 1)
        if !isStill {
            // The same spring as the circles', which SwiftUI moves.
            let move = CASpringAnimation(perceptualDuration: SwarmZoom.duration, bounce: SwarmZoom.bounce)
            move.keyPath = "transform"
            move.fromValue = from
            move.toValue = root.transform
            move.duration = move.settlingDuration
            root.add(move, forKey: "zoom")
        }
        CATransaction.commit()
    }

    private static func layer(for dot: VoiceSwarms.Dot) -> CALayer {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: dot.radius * 2, height: dot.radius * 2)
        layer.cornerRadius = dot.radius
        layer.position = dot.offset
        layer.opacity = dot.isExtra ? 0 : dotOpacity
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

    /// Slowly to and fro around its place, each its own way.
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
                track.show(dots.swarms.map { ($0.swarm, NSColor($0.color).cgColor) }, focus: dots.focus, zoom: dots.zoom, isStill: dots.isStill)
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
            track.show(dots.swarms.map { ($0.swarm, UIColor($0.color).resolvedColor(with: traitCollection).cgColor) }, focus: dots.focus, zoom: dots.zoom, isStill: dots.isStill)
        }
    }
}
#endif
