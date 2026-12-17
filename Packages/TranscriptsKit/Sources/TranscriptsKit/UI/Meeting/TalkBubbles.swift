import SwiftUI

/// One person's part of a meeting's conversation.
struct TalkShare: Equatable, Identifiable {
    var id: String
    var kind: Avatar.Kind
    var name: String
    /// Of everything said in the meeting, 0...1.
    var share: Double

    /// "Anna Weber, 46 %".
    var text: String {
        "\(name), \(max(share, 0.01).formatted(.percent.precision(.fractionLength(0)).locale(AppLocale.current)))"
    }
}

extension TalkShare {
    /// Who said how much, the most first. Someone with several voices (a meeting recorded in parts) counts once, and
    /// a cough or a scrap of a voice nobody knows is left out.
    static func of(_ speakers: [MeetingSpeaker], person: (String?) -> Person?) -> [TalkShare] {
        var result: [TalkShare] = []
        for speaker in speakers {
            let known = person(speaker.personId)
            let isMe = speaker.isMe || known?.isMe == true
            guard speaker.talkTime >= (known == nil && !isMe ? 4 : 1) else { continue }
            let id = isMe ? MeetingSpeaker.meKey : known?.id ?? speaker.key
            if let index = result.firstIndex(where: { $0.id == id }) {
                result[index].share += speaker.talkTime
            } else {
                let name = known?.name ?? (isMe ? Strings.me : speaker.displayLabel)
                let kind: Avatar.Kind = isMe ? .me(name: name) : known == nil ? .unknown(label: speaker.label) : .person(name: name)
                result.append(TalkShare(id: id, kind: kind, name: name, share: speaker.talkTime))
            }
        }
        let all = result.reduce(0) { $0 + $1.share }
        return result.map { share in
            var share = share
            share.share /= all
            return share
        }
        .sorted { ($1.share, $0.name) < ($0.share, $1.name) }
    }
}

/// Where the circles of a conversation go: their areas are as large as the shares. The largest comes first, at the top
/// left; every other one touches two before it, as close to the middle of them all as it gets, and together they fill
/// the box.
struct BubbleLayout: Equatable {
    struct Bubble: Equatable {
        var center: CGPoint
        var diameter: CGFloat
    }

    var bubbles: [Bubble] = []
    /// What they take of the box.
    var size = CGSize.zero

    /// Even someone who said one word is there to see: no circle is smaller than this part of the largest.
    private static let smallest = 0.3

    init(_ shares: [Double], in box: CGSize, gap: CGFloat, largest: CGFloat = .infinity) {
        guard let most = shares.max(), most > 0 else { return }
        let radii = shares.map { max((max($0, 0) / most).squareRoot(), Self.smallest) }
        let stretch = box.width / box.height
        var centers = [CGPoint.zero]
        var middle = CGPoint.zero, weight = radii[0] * radii[0]
        var frame = CGRect(x: -radii[0], y: -radii[0], width: radii[0] * 2, height: radii[0] * 2)
        for index in radii.indices.dropFirst() {
            let radius = radii[index]
            let free = Self.places(for: radius, beside: centers, radii, isWide: stretch > 1.2).filter { place in
                centers.indices.allSatisfy { hypot(place.x - centers[$0].x, place.y - centers[$0].y) >= radii[$0] + radius - 1e-6 }
            }
            // In a wide box the way to the side counts less.
            let distance = { (place: CGPoint) in hypot((place.x - middle.x) / stretch, place.y - middle.y) }
            // There is always a place: beside the circle furthest out.
            guard let center = free.min(by: { distance($0) < distance($1) }) else { return }
            centers.append(center)
            frame = frame.union(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            let area = radius * radius
            middle = CGPoint(x: (middle.x * weight + center.x * area) / (weight + area), y: (middle.y * weight + center.y * area) / (weight + area))
            weight += area
        }
        // The gap comes off every circle, so the outer ones may reach half of it over the edge.
        let scale = min((box.width + gap) / frame.width, (box.height + gap) / frame.height, (largest + gap) / (2 * (radii.max() ?? 1)))
        bubbles = zip(centers, radii).map { center, radius in
            Bubble(
                center: CGPoint(x: (center.x - frame.minX) * scale - gap / 2, y: (center.y - frame.minY) * scale - gap / 2),
                diameter: radius * 2 * scale - gap
            )
        }
        size = CGSize(width: frame.width * scale - gap, height: frame.height * scale - gap)
    }

    /// Where a circle touches two others; next to the first one, below it to the right.
    private static func places(for radius: Double, beside centers: [CGPoint], _ radii: [Double], isWide: Bool) -> [CGPoint] {
        guard centers.count > 1 else {
            let angle = isWide ? Double.pi / 7 : Double.pi / 4
            let reach = radii[0] + radius
            return [CGPoint(x: centers[0].x + reach * cos(angle), y: centers[0].y + reach * sin(angle))]
        }
        var places: [CGPoint] = []
        for first in centers.indices {
            for second in centers.indices where second > first {
                let toFirst = radii[first] + radius, toSecond = radii[second] + radius
                let dx = centers[second].x - centers[first].x, dy = centers[second].y - centers[first].y
                let distance = hypot(dx, dy)
                guard distance > 0, distance <= toFirst + toSecond else { continue }
                let along = (toFirst * toFirst - toSecond * toSecond + distance * distance) / (2 * distance)
                let aside = max(0, toFirst * toFirst - along * along).squareRoot()
                for side in [1.0, -1.0] {
                    places.append(CGPoint(
                        x: centers[first].x + (along * dx - side * aside * dy) / distance,
                        y: centers[first].y + (along * dy + side * aside * dx) / distance
                    ))
                }
            }
        }
        return places
    }
}

/// Everyone in a conversation as circles side by side, each as large as their part of it.
struct TalkBubbles: View {
    var shares: [TalkShare]
    var box: CGSize
    var gap: CGFloat = 2
    /// So that a meeting of two isn't two huge circles.
    var largest: CGFloat = .infinity
    /// Name and share where the pointer rests.
    var showsNames = false

    var body: some View {
        let layout = BubbleLayout(shares.map(\.share), in: box, gap: gap, largest: largest)
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(shares, layout.bubbles)), id: \.0.id) { share, bubble in
                Avatar(kind: share.kind, size: bubble.diameter, isSoft: true)
                    .modifier(NameTip(text: showsNames ? share.text : nil))
                    .position(bubble.center)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }

    private struct NameTip: ViewModifier {
        var text: String?

        func body(content: Content) -> some View {
            if let text { content.help(text) } else { content }
        }
    }
}

/// The picture in front of a recording in the list: who was in it, and who talked the most.
struct TalkPicture: View {
    var shares: [TalkShare]
    var size: CGFloat

    var body: some View {
        ZStack {
            if shares.isEmpty {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: size, height: size)
                    .background(Circle().fill(Theme.groupHeader))
            } else {
                TalkBubbles(shares: shares, box: CGSize(width: size, height: size), gap: 1.5, largest: size * 0.9)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
