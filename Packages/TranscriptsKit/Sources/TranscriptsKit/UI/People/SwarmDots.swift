import QuartzCore
import SwiftUI

/// The dots of the voice map: they fly out of their circle when the page opens and then float about their places. Each is
/// solid, deep in colour where it sounds like the person usually does and paler the less it does. Whoever stands out has
/// a soft glow of their colour behind them, and the rest of their dots join when one goes closer.
///
/// Core Animation moves them, as it does the bars of a recording, so the app has nothing to do while they float.
struct SwarmDots {
    struct Item {
        var swarm: VoiceSwarms.Swarm
        var tint: (ground: Color, ink: Color)
    }

    var swarms: [Item]
    /// The swarm that stands out; the others step back.
    var focus: String?
    var zoom = SwarmZoom()
    /// Where the dots of the person looked at closely go.
    var close: [CGPoint] = []
    /// They just stand there (Reduce Motion).
    var isStill: Bool

    /// How much wider a swarm is while it stands out.
    static let spread: CGFloat = 1.12
    /// How far the glow of a person looked at closely goes, beyond the map and under what is around it. On iPhone and
    /// iPad the map is a row of a list, which cuts off what leaves it.
    static let glow: CGFloat = Platform.isMobile ? 145 : 230
}

@MainActor
private final class SwarmTrack {
    let root = CALayer()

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

    /// From the middle outwards as light falls off, so there is no edge to see.
    private static let fading: [(place: Double, opacity: Double)] = (0...12).map { step in
        let place = Double(step) / 12
        return (place, 0.24 * (exp(-place * place * 4.2) - exp(-4.2)) / (1 - exp(-4.2)))
    }

    func show(_ items: [(swarm: VoiceSwarms.Swarm, ground: CGColor, ink: CGColor)], focus: String?, zoom: SwarmZoom, close: [CGPoint], isStill: Bool) {
        let isFirst = groups.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ids = Set(items.map(\.swarm.id))
        for (id, group) in groups where !ids.contains(id) {
            group.layer.removeFromSuperlayer()
            groups[id] = nil
        }
        for (swarm, ground, ink) in items {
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
                group.cloud.bounds = CGRect(x: 0, y: 0, width: swarm.reach * 4, height: swarm.reach * 4)
                if focus == swarm.id, zoom == self.zoom { place(group, at: close, springs: false) }
            }
            for (dot, layer) in zip(swarm.dots, group.dots) { layer.backgroundColor = Self.mix(ground, ink, 0.12 + 0.75 * dot.likeness) }
            let light = Self.light(of: ink)
            group.cloud.colors = Self.fading.map { light.copy(alpha: $0.opacity) ?? light }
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
        stepForward(focus, zoom: zoom, close: close, isStill: isStill)
    }

    private func newGroup(_ swarm: VoiceSwarms.Swarm, index: Int, isStill: Bool) -> Group {
        let cloud = CAGradientLayer()
        cloud.type = .radial
        cloud.startPoint = CGPoint(x: 0.5, y: 0.5)
        cloud.endPoint = CGPoint(x: 1, y: 1)
        cloud.locations = Self.fading.map { $0.place as NSNumber }
        let layer = CALayer()
        let drifts = (0..<4).map { number in
            let drift = CALayer()
            layer.addSublayer(drift)
            if !isStill { float(drift, seed: index * 3 + number) }
            return drift
        }
        return Group(swarm: swarm, layer: layer, cloud: cloud, drifts: drifts, dots: [])
    }

    private func stepForward(_ focus: String?, zoom: SwarmZoom, close: [CGPoint], isStill: Bool) {
        let zooms = zoom != self.zoom
        guard focus != self.focus || zooms else { return }
        let isClose = zoom != SwarmZoom()
        let before = self.focus
        self.focus = focus
        CATransaction.begin()
        CATransaction.setAnimationDuration(zooms ? 0.35 : 0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (id, group) in groups {
            let isFocus = focus == id
            group.layer.opacity = focus == nil || isFocus ? 1 : isClose ? 0 : 0.22
            group.cloud.opacity = isFocus ? 1 : 0
            let scale = isFocus && !isClose ? SwarmDots.spread : 1
            group.layer.transform = CATransform3DMakeScale(scale, scale, 1)
            let glow = isFocus && isClose ? SwarmDots.glow / (group.swarm.reach * 2 * zoom.scale) : 1
            group.cloud.transform = CATransform3DMakeScale(glow, glow, 1)
            for (dot, layer) in zip(group.swarm.dots, group.dots) where dot.isExtra {
                layer.opacity = isFocus && isClose ? 1 : 0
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
            let move = Self.spring("transform")
            move.fromValue = from
            move.toValue = root.transform
            root.add(move, forKey: "zoom")
        }
        for id in Set([before, focus].compactMap { $0 }) {
            guard let group = groups[id] else { continue }
            place(group, at: isClose && id == focus ? close : group.swarm.dots.map { $0.offset }, springs: !isStill)
        }
        CATransaction.commit()
    }

    /// The same spring as the circles', which SwiftUI moves.
    private static func spring(_ key: String) -> CASpringAnimation {
        let spring = CASpringAnimation(perceptualDuration: SwarmZoom.duration, bounce: SwarmZoom.bounce)
        spring.keyPath = key
        spring.duration = spring.settlingDuration
        return spring
    }

    private func place(_ group: Group, at points: [CGPoint], springs: Bool) {
        for (layer, point) in zip(group.dots, points) where layer.position != point {
            if springs {
                let move = Self.spring("position")
                move.fromValue = (layer.presentation() ?? layer).position
                move.toValue = point
                layer.add(move, forKey: "place")
            }
            layer.position = point
        }
    }

    /// A bright colour of the same hue: the ink itself, made to be read, would lie on the page as a grey haze.
    private static func light(of ink: CGColor) -> CGColor {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let parts = ink.converted(to: space, intent: .defaultIntent, options: nil)?.components, parts.count >= 3,
              let most = parts.prefix(3).max(), let least = parts.prefix(3).min(), most > 0 else { return ink }
        // A person's colour becomes vivid, the user's grey stays one.
        let isGrey = (most - least) / most < 0.2
        let scaled = parts.prefix(3).map { part in
            isGrey ? part / most * 0.72 : 0.96 * (1 - 0.48 * (most - part) / (most - least))
        }
        return CGColor(colorSpace: space, components: scaled + [1]) ?? ink
    }

    private static func mix(_ one: CGColor, _ other: CGColor, _ part: Double) -> CGColor {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let a = one.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              let b = other.converted(to: space, intent: .defaultIntent, options: nil)?.components else { return other }
        return CGColor(colorSpace: space, components: zip(a, b).map { $0 + ($1 - $0) * part }) ?? other
    }

    private static func layer(for dot: VoiceSwarms.Dot) -> CALayer {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: dot.radius * 2, height: dot.radius * 2)
        layer.cornerRadius = dot.radius
        layer.position = dot.offset
        layer.opacity = dot.isExtra ? 0 : 1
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
        for (key, reach) in [("position.x", 1.4 * cos(angle)), ("position.y", 1.4 * sin(angle))] {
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
            // The glow goes beyond the map.
            clipsToBounds = false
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
                track.show(dots.swarms.map { ($0.swarm, NSColor($0.tint.ground).cgColor, NSColor($0.tint.ink).cgColor) }, focus: dots.focus, zoom: dots.zoom, close: dots.close, isStill: dots.isStill)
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
            func color(_ color: Color) -> CGColor { UIColor(color).resolvedColor(with: traitCollection).cgColor }
            track.show(dots.swarms.map { ($0.swarm, color($0.tint.ground), color($0.tint.ink)) }, focus: dots.focus, zoom: dots.zoom, close: dots.close, isStill: dots.isStill)
        }
    }
}
#endif
