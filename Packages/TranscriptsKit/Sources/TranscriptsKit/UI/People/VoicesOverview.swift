import SwiftUI

/// Everyone's voices at a glance: each person stands where their voice lies, people who sound alike near each other,
/// with a few dots around them for how their lines scatter. Voices without a name are the dashed circles in between.
///
/// It is a picture, not a chart: the places are roughly right, and moved apart until everyone can be seen.
struct VoicesOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A person who stands out while the others step back (hovered in the list below).
    var highlighted: String?

    @State private var places: VoicePlaces?
    @State private var width: CGFloat = 0
    @State private var hovered: String?

    static let height: CGFloat = 250

    /// The places of the last visit, so the page opens with them.
    private static var known: (signature: String, places: VoicePlaces)?

    /// One voice alone is no picture.
    static func isWorthShowing(_ model: AppModel) -> Bool {
        model.peopleStats.count { $0.voiceSamples > 0 } + model.reviews.count > 1
    }

    /// Changes whenever a voice or an unnamed voice does.
    private var signature: String {
        let voices = model.voiceLibrary.profiles.map { "\($0.key):\($0.value.samples.count):\($0.value.groups.count)" }.sorted()
        return (voices + model.people.map(\.id) + model.reviews.map(\.id)).joined(separator: "|")
    }

    private var focused: String? { hovered ?? highlighted }

    var body: some View {
        let swarms = places.map { VoiceSwarms($0, in: CGSize(width: width, height: Self.height)).swarms } ?? []
        // Someone in the list whose voice the app doesn't know makes nobody step back.
        let focus = swarms.contains { $0.id == focused } ? focused : nil
        ZStack(alignment: .topLeading) {
            SwarmDots(swarms: swarms.map { SwarmDots.Item(swarm: $0, color: color(of: $0.id)) }, focus: focus, isStill: reduceMotion)
            ForEach(Array(swarms.enumerated()), id: \.element.id) { index, swarm in
                circle(swarm, focus: focus)
                    .modifier(Arrival(delay: swarm.delay, fades: reduceMotion))
                    .debugFrame("voice.\(swarm.id)")
                    .position(swarm.center)
                    .accessibilitySortPriority(Double(-index))
            }
            if let focus, let swarm = swarms.first(where: { $0.id == focus }) {
                name(of: swarm)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hovered = VoiceSwarms.nearest(to: location, in: swarms)?.id
            case .ended: hovered = nil
            }
        }
        .animation(.easeOut(duration: 0.22), value: focus)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Stimmenkarte"))
        .accessibilityIdentifier("people.map")
        .task(id: signature) { await update() }
    }

    private func update() async {
        let signature = signature
        if Self.known?.signature != signature {
            let library = model.voiceLibrary, people = model.people, reviews = model.reviews
            let places = await Task.detached(priority: .userInitiated) { VoicePlaces(library: library, people: people, reviews: reviews) }.value
            guard !Task.isCancelled else { return }
            Self.known = (signature, places)
        }
        if places == nil {
            places = Self.known?.places
        } else {
            withAnimation(Theme.spring) { places = Self.known?.places }
        }
    }

    // MARK: Pieces

    private func kind(of id: String) -> Avatar.Kind {
        guard let person = model.person(id) else { return .unknown(label: "?") }
        return person.isMe ? .me(name: person.name) : .person(name: person.name)
    }

    private func color(of id: String) -> Color {
        guard let person = model.person(id), !person.isMe else { return Theme.textSecondary }
        return Theme.tint(for: person.name).ink
    }

    private func circle(_ swarm: VoiceSwarms.Swarm, focus: String?) -> some View {
        Button {
            if let meetingId = swarm.meetingId { model.startNaming(meetingId) } else { model.openPersonId = swarm.id }
        } label: {
            Avatar(kind: kind(of: swarm.id), size: swarm.radius * 2, isSoft: true)
                // A finger needs more than the small circles offer.
                .padding(Platform.isMobile ? max(0, 20 - swarm.radius) : 4)
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .scaleEffect(focus == swarm.id ? 1.12 : 1)
        // A voice without a name is quieter than the people.
        .opacity((focus == nil || focus == swarm.id ? 1 : 0.22) * (swarm.meetingId != nil && focus != swarm.id ? 0.65 : 1))
        .accessibilityLabel(Text(verbatim: title(of: swarm)))
    }

    private func title(of swarm: VoiceSwarms.Swarm) -> String {
        model.person(swarm.id)?.name ?? String(localized: "Wer ist das?")
    }

    /// The name under the swarm it belongs to, or over it at the lower edge.
    private func name(of swarm: VoiceSwarms.Swarm) -> some View {
        let below = swarm.center.y + swarm.reach * SwarmDots.spread + 12
        let y = below <= Self.height - 8 ? below : swarm.center.y - swarm.reach * SwarmDots.spread - 12
        return Text(verbatim: title(of: swarm))
            .font(Platform.isMobile ? .subheadline.weight(.semibold) : .system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.text)
            .fixedSize()
            .alignmentGuide(.leading) { size in
                // Centred, but never over the side.
                -min(max(swarm.center.x - size.width / 2, 0), max(width - size.width, 0))
            }
            .alignmentGuide(.top) { size in size.height / 2 - y }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .id(swarm.id)
            .transition(.opacity)
    }
}

/// A circle that springs up at its place when it comes in.
private struct Arrival: ViewModifier {
    var delay: Double
    var fades: Bool
    @State private var arrived = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(arrived || fades ? 1 : 0.2)
            .opacity(arrived ? 1 : 0)
            .onAppear {
                withAnimation(fades ? .easeOut(duration: 0.3) : .spring(duration: 0.6, bounce: 0.32).delay(delay)) { arrived = true }
            }
    }
}

/// Where each voice lies among the others, worked out once per change of the voices.
struct VoicePlaces: Equatable, Sendable {
    struct Voice: Equatable, Sendable {
        /// The person's, or the review's for a voice without a name.
        var id: String
        /// Where a voice without a name was heard.
        var meetingId: String?
        /// −1...1
        var x: Double
        var y: Double
        /// Seconds the app has heard.
        var speech: Double
        /// Some of the lines, seen from the middle.
        var lines: [Line] = []
    }

    struct Line: Equatable, Sendable {
        var x: Double
        var y: Double
        var duration: Double
    }

    var voices: [Voice] = []

    /// The longest lines of each person; more would not show.
    private static let linesPerPerson = 60
    /// The map is about the people, so only the first few voices that wait for a name are on it.
    private static let unknownShown = 8

    init(voices: [Voice]) { self.voices = voices }

    init(library: VoiceLibrary, people: [Person], reviews: [VoiceReview]) {
        struct Entry { var id: String; var samples: [VoiceSample]; var isMain: [Bool]; var speech: Double }
        var entries: [Entry] = []
        var vectors: [[Float]] = [], fitting: [Int] = []
        for person in people.sorted(by: { $0.id < $1.id }) {
            guard let profile = library.profiles[person.id], profile.hasVoice else { continue }
            // The place is that of the voice the app has heard the most; another one shows in the dots.
            let main = Set(profile.groups.filter(\.isTrusted).max { $0.members.count < $1.members.count }?.members ?? [])
            let lines = profile.samples.indices.filter { !profile.samples[$0].ignored }
            guard !lines.isEmpty else { continue }
            let shown = lines.sorted { profile.samples[$0].duration > profile.samples[$1].duration }.prefix(Self.linesPerPerson)
            for index in shown {
                if main.contains(index) { fitting.append(vectors.count) }
                vectors.append(profile.samples[index].embedding)
            }
            entries.append(Entry(
                id: person.id, samples: shown.map { profile.samples[$0] }, isMain: shown.map(main.contains),
                speech: lines.reduce(0) { $0 + profile.samples[$1].duration }
            ))
        }
        let unknown = Array(reviews.filter { $0.speaker.embedding != nil }.prefix(Self.unknownShown))
        vectors += unknown.map { [Float](embeddingData: $0.speaker.embedding!) }
        guard !vectors.isEmpty else { return }

        let points = VoiceMath.projection(vectors, fitting: fitting.count >= 3 ? fitting : nil).map { (x: Double($0.x), y: Double($0.y)) }
        var start = 0
        for entry in entries {
            let own = Array(points[start..<(start + entry.samples.count)])
            start += own.count
            let middle = zip(own, entry.isMain).filter(\.1).map(\.0)
            let basis = middle.isEmpty ? own : middle
            let x = basis.reduce(0) { $0 + $1.x } / Double(basis.count), y = basis.reduce(0) { $0 + $1.y } / Double(basis.count)
            voices.append(Voice(
                id: entry.id, x: x, y: y, speech: entry.speech,
                lines: zip(own, entry.samples).map { Line(x: $0.x - x, y: $0.y - y, duration: $1.duration) }
            ))
        }
        for (point, review) in zip(points[start...], unknown) {
            voices.append(Voice(id: review.id, meetingId: review.speaker.meetingId, x: point.x, y: point.y, speech: 0))
        }
    }
}

/// The map drawn into a box: a circle per voice and the dots around it, none over another.
struct VoiceSwarms: Equatable {
    struct Swarm: Equatable, Identifiable {
        var id: String
        var meetingId: String?
        var center: CGPoint
        /// Of the circle.
        var radius: CGFloat
        /// How far the dots go.
        var reach: CGFloat
        var dots: [Dot] = []
        /// They come in from the middle outwards.
        var delay: Double = 0
    }

    struct Dot: Equatable {
        /// From the circle's middle.
        var offset: CGPoint
        var radius: CGFloat
        var opacity: Double
    }

    var swarms: [Swarm] = []

    /// Of the circle of whoever spoke the most, in a box that is neither empty nor crowded.
    private static let largest: CGFloat = 26
    private static let unknown: CGFloat = 9

    init(_ places: VoicePlaces, in size: CGSize) {
        guard size.width > 80, size.height > 80, !places.voices.isEmpty else { return }
        let most = max(places.voices.map(\.speech).max() ?? 0, 1)
        swarms = places.voices.map { voice in
            guard voice.meetingId == nil else {
                return Swarm(id: voice.id, meetingId: voice.meetingId, center: .zero, radius: Self.unknown, reach: Self.unknown + 4)
            }
            // Hours against minutes: the root of the root, or one person would be all there is to see.
            let radius = Self.largest * max(pow(voice.speech / most, 0.25), 0.5)
            return Swarm(id: voice.id, center: .zero, radius: radius, reach: radius * 1.6 + 8)
        }
        let taken = swarms.reduce(0) { $0 + .pi * $1.reach * $1.reach }
        let scale = min(1.3, (0.42 * size.width * size.height / taken).squareRoot())
        for index in swarms.indices {
            swarms[index].radius *= scale
            swarms[index].reach *= scale
        }
        place(places.voices, in: size)
        for index in swarms.indices {
            swarms[index].dots = Self.dots(places.voices[index], share: places.voices[index].speech / most, around: swarms[index], scale: scale)
            let center = swarms[index].center
            swarms[index].delay = hypot((center.x / size.width - 0.5) * 2, (center.y / size.height - 0.5) * 2) * 0.28
        }
    }

    /// Everyone near where their voice lies, then apart until no two swarms overlap.
    private mutating func place(_ voices: [VoicePlaces.Voice], in size: CGSize) {
        // Mostly by order, so that a few voices far out don't push all others into one spot.
        let x = Self.spread(voices.map(\.x)), y = Self.spread(voices.map(\.y))
        let room = { (swarm: Swarm) in CGRect(origin: .zero, size: size).insetBy(dx: swarm.reach, dy: swarm.reach) }
        let targets = swarms.indices.map { index in
            let room = room(swarms[index])
            return CGPoint(x: room.minX + room.width * x[index], y: room.minY + room.height * y[index])
        }
        var centers = targets
        for round in 0..<400 {
            // At first they are drawn to their places; in the end only the distance counts.
            let pull = round < 200 ? 0.04 : 0
            for index in centers.indices {
                centers[index].x += (targets[index].x - centers[index].x) * pull
                centers[index].y += (targets[index].y - centers[index].y) * pull
            }
            var moved = false
            for first in centers.indices {
                for second in centers.indices where second > first {
                    var dx = centers[second].x - centers[first].x, dy = centers[second].y - centers[first].y
                    var distance = hypot(dx, dy)
                    let missing = swarms[first].reach + swarms[second].reach - distance
                    guard missing > 0.1 else { continue }
                    moved = true
                    if distance < 0.01 {
                        // At the very same place: apart in a direction of their own.
                        (dx, dy, distance) = (cos(Double(second) * 2.4), sin(Double(second) * 2.4), 1)
                    }
                    let step = missing / 2 / distance
                    centers[first].x -= dx * step
                    centers[first].y -= dy * step
                    centers[second].x += dx * step
                    centers[second].y += dy * step
                }
            }
            for index in centers.indices {
                let room = room(swarms[index])
                centers[index].x = min(max(centers[index].x, room.minX), room.maxX)
                centers[index].y = min(max(centers[index].y, room.minY), room.maxY)
            }
            if round >= 200, !moved { break }
        }
        for index in swarms.indices { swarms[index].center = centers[index] }
    }

    /// 0...1 for each value: a third where it lies between the least and the greatest, the rest its place in their order.
    private static func spread(_ values: [Double]) -> [Double] {
        guard let least = values.min(), let greatest = values.max(), greatest > least else { return values.map { _ in 0.5 } }
        let order = values.indices.sorted { (values[$0], $0) < (values[$1], $1) }
        var result = values.map { ($0 - least) / (greatest - least) * 0.35 }
        for (rank, index) in order.enumerated() { result[index] += Double(rank) / Double(values.count - 1) * 0.65 }
        return result
    }

    /// A handful of the person's lines: the direction and the distance are roughly theirs, and none covers another.
    private static func dots(_ voice: VoicePlaces.Voice, share: Double, around swarm: Swarm, scale: CGFloat) -> [Dot] {
        guard !voice.lines.isEmpty else { return [] }
        let count = min(voice.lines.count, 6 + Int(10 * pow(share, 0.35)))
        let lines = (0..<count).map { voice.lines[$0 * voice.lines.count / count] }
        let angles = lines.map { atan2($0.y, $0.x) }
        let farthest = lines.map { hypot($0.x, $0.y) }
        let byAngle = lines.indices.sorted { (angles[$0], $0) < (angles[$1], $1) }
        let byDistance = lines.indices.sorted { (farthest[$0], $0) < (farthest[$1], $1) }
        var dots: [Dot] = []
        for (rank, index) in byDistance.enumerated() {
            let radius = (1.5 + min(lines[index].duration, 20) / 20 * 2.2) * min(scale, 1.1)
            // All around, with more of them where more lines lie.
            let even = Double(byAngle.firstIndex(of: index)!) / Double(count) * 2 * .pi - .pi
            var angle = even * 0.65 + angles[index] * 0.35
            let outward = count == 1 ? 0.3 : Double(rank) / Double(count - 1)
            let near = swarm.radius + radius + 3, far = swarm.reach - radius
            let distance = near + max(far - near, 0) * pow(outward, 0.8)
            for _ in 0..<24 {
                let offset = CGPoint(x: distance * cos(angle), y: distance * sin(angle))
                if dots.allSatisfy({ hypot($0.offset.x - offset.x, $0.offset.y - offset.y) >= $0.radius + radius + 1.5 }) {
                    dots.append(Dot(offset: offset, radius: radius, opacity: 0.5 - 0.26 * outward))
                    break
                }
                angle += 0.27
            }
        }
        return dots
    }

    /// The voice under the pointer, or right beside it.
    static func nearest(to location: CGPoint, in swarms: [Swarm]) -> Swarm? {
        swarms
            .map { (swarm: $0, distance: hypot($0.center.x - location.x, $0.center.y - location.y) - $0.reach) }
            .filter { $0.distance <= 4 }
            .min { $0.distance < $1.distance }?.swarm
    }
}
