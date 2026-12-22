import SwiftUI

/// Everyone's voices at a glance: each dot is something a person said, placed so that what sounds alike lies close
/// together, and each person's circle stands in the middle of their dots. Where two people's dots mingle, they sound
/// alike. Voices without a name are the dashed circles in between.
///
/// A click on a person goes closer: more of their dots, and a few words about them beside it.
struct VoicesOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A person who stands out while the others step back (hovered in the list below).
    var highlighted: String?

    @State private var places: VoicePlaces?
    @State private var width: CGFloat = 0
    @State private var hovered: String?
    /// The person looked at closely.
    @State private var selected: String?

    static let height: CGFloat = 270

    /// The map as it was last drawn: worked out again when the voices or the width change, not with every hover.
    @State private var drawing = Drawing()

    @MainActor
    private final class Drawing {
        private var places: VoicePlaces?
        private var size = CGSize.zero
        private var swarms: [VoiceSwarms.Swarm] = []

        func swarms(of places: VoicePlaces, in size: CGSize) -> [VoiceSwarms.Swarm] {
            if places != self.places || size != self.size {
                swarms = VoiceSwarms(places, in: size).swarms
                (self.places, self.size) = (places, size)
            }
            return swarms
        }
    }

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

    var body: some View {
        let size = CGSize(width: width, height: Self.height)
        let swarms = places.map { drawing.swarms(of: $0, in: size) } ?? []
        let close = swarms.first { $0.id == selected }
        // Someone in the list whose voice the app doesn't know makes nobody step back.
        let focus = close?.id ?? (swarms.contains { $0.id == hovered ?? highlighted } ? hovered ?? highlighted : nil)
        let zoom = close.map { SwarmZoom(on: $0, in: size) } ?? SwarmZoom()
        ZStack(alignment: .topLeading) {
            SwarmDots(
                swarms: swarms.map { SwarmDots.Item(swarm: $0, tint: tint(of: $0.id)) }, focus: focus, zoom: zoom,
                close: close.map { $0.closeUp(zoom, in: size) } ?? [], isStill: reduceMotion
            )
            ForEach(Array(swarms.enumerated()), id: \.element.id) { index, swarm in
                circle(swarm, focus: focus, zoom: zoom)
                    .modifier(Arrival(delay: swarm.delay, fades: reduceMotion))
                    .debugFrame("voice.\(swarm.id)")
                    .position(zoom.place(swarm.center))
                    .accessibilitySortPriority(Double(-index))
            }
            if close == nil, let focus, let swarm = swarms.first(where: { $0.id == focus }) {
                name(of: swarm)
            }
            if let close {
                PersonGlance(personId: close.id, select: { select($0) }, close: { select(nil) })
                    .frame(width: width * (1 - SwarmZoom.side(for: width) * 2), height: Self.height)
                    .offset(x: width * SwarmZoom.side(for: width) * 2)
                    .id(close.id)
                    // Once the others have made room.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: reduceMotion ? 0 : 12)).animation(.easeOut(duration: 0.35).delay(0.18)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))
                    ))
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { select(nil) }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hovered = VoiceSwarms.nearest(to: location, in: swarms)?.id
            case .ended: hovered = nil
            }
        }
        // Stepping forward and back under the pointer; going closer brings its own spring, which the dots share.
        .transaction(value: focus) { if $0.animation == nil { $0.animation = .easeOut(duration: 0.22) } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Stimmenkarte"))
        .accessibilityIdentifier("people.map")
        .task(id: signature) { await update() }
    }

    private func select(_ id: String?) {
        guard id != selected else { return }
        if model.player.stopAt != nil { model.player.pause() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : SwarmZoom.animation) { selected = id }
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

    private func tint(of id: String) -> (ground: Color, ink: Color) {
        guard let person = model.person(id), !person.isMe else { return (Avatar.softGrey, Theme.textSecondary) }
        return Theme.tint(for: person.name)
    }

    private func circle(_ swarm: VoiceSwarms.Swarm, focus: String?, zoom: SwarmZoom) -> some View {
        let isClose = zoom != SwarmZoom()
        return Button {
            if let meetingId = swarm.meetingId { model.startNaming(meetingId) } else { select(selected == swarm.id ? nil : swarm.id) }
        } label: {
            GrowingAvatar(kind: kind(of: swarm.id), size: swarm.radius * 2 * (isClose ? zoom.scale : focus == swarm.id ? SwarmDots.spread : 1))
                // Set apart from its own glow.
                .background { Circle().fill(Theme.panel).padding(isClose && focus == swarm.id ? -3.5 : 0) }
                // A finger needs more than the small circles offer.
                .padding(Platform.isMobile ? max(0, 20 - swarm.radius) : 4)
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        // A voice without a name is quieter than the people.
        .opacity((focus == nil || focus == swarm.id ? 1 : isClose ? 0 : 0.22) * (swarm.meetingId != nil && focus != swarm.id ? 0.65 : 1))
        .allowsHitTesting(!isClose || focus == swarm.id)
        .accessibilityHidden(isClose && focus != swarm.id)
        .accessibilityLabel(Text(verbatim: title(of: swarm)))
    }

    private func title(of swarm: VoiceSwarms.Swarm) -> String {
        model.person(swarm.id)?.name ?? String(localized: "Wer ist das?")
    }

    /// The name right under its circle, over the dots, or above it at the lower edge.
    private func name(of swarm: VoiceSwarms.Swarm) -> some View {
        let away = swarm.radius * SwarmDots.spread + 13
        let y = swarm.center.y + away <= Self.height - 8 ? swarm.center.y + away : swarm.center.y - away
        return Text(verbatim: title(of: swarm))
            .font(Platform.isMobile ? .subheadline.weight(.semibold) : .system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.panel.opacity(0.85)))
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

/// A circle drawn anew at every size on its way to a larger one. Scaled up like a picture, its letters would blur.
private struct GrowingAvatar: View, @MainActor Animatable {
    var kind: Avatar.Kind
    var size: CGFloat

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    var body: some View { Avatar(kind: kind, size: size, isSoft: true) }
}

/// How the map goes closer to one person: they move to the left, where the words beside them leave room.
struct SwarmZoom: Equatable {
    var scale: CGFloat = 1
    var shift = CGSize.zero

    static let duration = 0.6
    static let bounce = 0.14
    static let animation = Animation.spring(duration: duration, bounce: bounce)

    init() {}

    init(on swarm: VoiceSwarms.Swarm, in size: CGSize) {
        // Their circle becomes as large as leaves room for their dots around it.
        scale = min(max(min(34, Self.room(in: size) * 0.36) / max(swarm.radius, 1), 1.1), 2.4)
        shift = CGSize(width: size.width * Self.side(for: size.width) - swarm.center.x * scale, height: size.height / 2 - swarm.center.y * scale)
    }

    /// How far from the person their dots may go.
    static func room(in size: CGSize) -> CGFloat { min(size.width * side(for: size.width), size.height / 2) - 10 }

    /// Where the person stands, as a part of the width.
    static func side(for width: CGFloat) -> CGFloat { width < 500 ? 0.22 : 0.24 }

    func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale + shift.width, y: point.y * scale + shift.height)
    }
}

/// A few words about the person looked at closely: how much the app has heard, whom they sound like, their voice to
/// listen to, and the way to everything else about them.
private struct PersonGlance: View {
    @Environment(AppModel.self) private var model
    let personId: String
    var select: (String) -> Void
    var close: () -> Void

    var body: some View {
        if let stats = model.peopleStats.first(where: { $0.person.id == personId }) {
            VStack(alignment: .leading, spacing: 0) {
                Text(stats.person.name)
                    .font(Platform.isMobile ? .title3.bold() : .system(size: 21, weight: .bold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.heard(stats))
                    if let alike {
                        LinkedSentence(
                            text: String(localized: "Klingt ähnlich wie \(alike.name)", comment: "people: whose voice is close to this person's"),
                            links: [SentenceLink(text: alike.name, id: alike.id)]
                        ) { id, _ in select(id) }
                    } else if main != nil {
                        Text("Klingt wie niemand sonst", comment: "people: nobody else's voice is close to this person's")
                    }
                }
                .font(Platform.isMobile ? .subheadline : .system(size: 13.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
                HStack(spacing: 8) {
                    PersonVoiceButton(personId: personId)
                    Button("Mehr") { model.open(person: personId) }
                        .accessibilityIdentifier("glance.open")
                        .debugFrame("glance.open")
                }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
                .padding(.top, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                IconButton(systemName: "xmark", label: String(localized: "Schließen"), action: close)
                    .accessibilityIdentifier("glance.close")
                    .debugFrame("glance.close")
            }
        }
    }

    /// "12 Meetings, 42 min gesprochen".
    private static func heard(_ stats: PersonStats) -> String {
        var parts = [String(localized: "\(stats.meetings) Meetings", comment: "plural: meetings")]
        if stats.talkTime > 0 { parts.append(String(localized: "\(TimeFormat.duration(stats.talkTime)) gesprochen", comment: "how long a person spoke, e.g. 42 min")) }
        return parts.joined(separator: ", ")
    }

    private var profile: VoiceProfile? { model.voiceLibrary.profiles[personId] }
    private var main: VoiceProfile.Group? { profile?.mainVoice }

    /// Whose voice is the closest, if it is close at all: from where the app says so of an unknown voice too.
    private var alike: Person? {
        guard let main else { return nil }
        let others = model.voiceLibrary.profiles.filter { $0.key != personId }
            .compactMap { id, profile in profile.mainVoice.map { (id: id, similarity: VoiceMath.cosine($0.centroid, main.centroid)) } }
        guard let best = others.max(by: { ($0.similarity, $1.id) < ($1.similarity, $0.id) }), best.similarity >= 0.45 else { return nil }
        return model.person(best.id)
    }
}

/// Plays a person's voice: their longest line that can be played. Not there without one.
struct PersonVoiceButton: View {
    @Environment(AppModel.self) private var model
    let personId: String

    var body: some View {
        if let sample {
            Button { play(sample) } label: {
                Label("Anhören", systemImage: isPlaying(sample) ? "pause.fill" : "play.fill")
            }
            .debugFrame("person.play")
        }
    }

    private var sample: VoiceSample? {
        guard let profile = model.voiceLibrary.profiles[personId], let main = profile.mainVoice else { return nil }
        return main.members.map { profile.samples[$0] }
            .filter { $0.start != nil && $0.source != .legacy && $0.meetingId.map(AudioArchiver.hasAudio) == true }
            .max { $0.duration < $1.duration }
    }

    private func end(of sample: VoiceSample) -> Double { (sample.start ?? 0) + min(sample.duration, 12) }

    private func isPlaying(_ sample: VoiceSample) -> Bool {
        model.player.isPlaying && model.player.meetingId == sample.meetingId && model.player.stopAt == end(of: sample)
    }

    private func play(_ sample: VoiceSample) {
        guard let meetingId = sample.meetingId, let start = sample.start else { return }
        if isPlaying(sample) {
            model.player.pause()
        } else {
            Task { await model.player.play(meetingId: meetingId, from: start, until: end(of: sample)) }
        }
    }
}

/// One person as the map of all voices shows them, by themselves: their circle among the things they said.
struct PersonSwarm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let person: Person
    var size: CGSize

    @State private var swarm: VoiceSwarms.Swarm?

    /// Drawn in a smaller box and enlarged: the circle is meant to be larger than on the map with everyone.
    private static let scale: CGFloat = Platform.isMobile ? 1.3 : 1.55

    var body: some View {
        var zoom = SwarmZoom()
        let _ = zoom.scale = Self.scale
        ZStack {
            if let swarm {
                SwarmDots(swarms: [SwarmDots.Item(swarm: swarm, tint: tint)], zoom: zoom, isStill: reduceMotion)
            }
            Avatar(kind: person.isMe ? .me(name: person.name) : .person(name: person.name), size: (swarm?.radius ?? 21) * 2 * Self.scale, isSoft: true)
                .position(swarm.map { zoom.place($0.center) } ?? CGPoint(x: size.width / 2, y: size.height / 2))
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .task(id: "\(person.id)\(model.voiceLibrary.profiles[person.id]?.samples.count ?? 0)") {
            let library = model.voiceLibrary, people = model.people, id = person.id
            let box = CGSize(width: size.width / Self.scale, height: size.height / Self.scale)
            let found = await Task.detached(priority: .userInitiated) { () -> VoiceSwarms.Swarm? in
                // Placed among everyone, so their dots lie as they do on the map.
                let own = VoicePlaces(library: library, people: people, reviews: []).voices.filter { $0.id == id }
                return VoiceSwarms(VoicePlaces(voices: own), in: box).swarms.first
            }.value
            guard !Task.isCancelled else { return }
            swarm = found
        }
    }

    private var tint: (ground: Color, ink: Color) {
        person.isMe ? (Avatar.softGrey, Theme.textSecondary) : Theme.tint(for: person.name)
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
        /// Roughly −1...1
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
        var vectors: [[Float]] = [], fitting: [Int] = [], middles: [[Float]] = []
        for person in people.sorted(by: { $0.id < $1.id }) {
            guard let profile = library.profiles[person.id], profile.hasVoice else { continue }
            // The place is that of the voice the app has heard the most; another one shows in the dots.
            let voice = profile.mainVoice
            let main = Set(voice?.members ?? [])
            if let voice { middles.append(voice.centroid) }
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

        // Seen from where the people differ the most, not their lines: one person's loud and quiet ones would otherwise
        // decide the view, and everyone else would lie in a heap.
        let lines = vectors.count
        if middles.count >= 4 {
            fitting = Array(lines..<(lines + middles.count))
            vectors += middles
        }
        let points = VoiceMath.projection(vectors, fitting: fitting.count >= 3 ? fitting : nil, clamped: false).prefix(lines).map { (x: Double($0.x), y: Double($0.y)) }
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

/// The map drawn into a box: every line a dot where it lies, and a circle per voice in the middle of its dots.
struct VoiceSwarms: Equatable {
    struct Swarm: Equatable, Identifiable {
        var id: String
        var meetingId: String?
        var center: CGPoint
        /// Of the circle.
        var radius: CGFloat
        /// How far most of the dots go.
        var reach: CGFloat
        var dots: [Dot] = []
        /// They come in from the middle outwards.
        var delay: Double = 0
    }

    struct Dot: Equatable {
        /// From the circle's middle.
        var offset: CGPoint
        var radius: CGFloat
        /// How much it sounds like the person usually does, 0...1: the closer, the deeper its colour.
        var likeness: Double
        /// Only there when one looks closely.
        var isExtra = false
    }

    var swarms: [Swarm] = []

    /// Of the circle of whoever spoke the most, in a box that isn't crowded.
    private static let largest: CGFloat = 21
    private static let unknown: CGFloat = 8.5
    /// Between the box's edge and the voices furthest out.
    private static let margin: CGFloat = 46
    /// Between two circles.
    private static let gap: CGFloat = 7

    init(_ places: VoicePlaces, in size: CGSize) {
        guard size.width > 80, size.height > 80, !places.voices.isEmpty else { return }
        let most = max(places.voices.map(\.speech).max() ?? 0, 1)
        swarms = places.voices.map { voice in
            guard voice.meetingId == nil else {
                return Swarm(id: voice.id, meetingId: voice.meetingId, center: .zero, radius: Self.unknown, reach: Self.unknown)
            }
            // Hours against minutes: the root of the root, or one person would be all there is to see.
            let radius = Self.largest * max(pow(voice.speech / most, 0.25), 0.55)
            return Swarm(id: voice.id, center: .zero, radius: radius, reach: radius)
        }
        let taken = swarms.reduce(0) { $0 + pow($1.radius * 2 + Self.gap, 2) }
        let scale = min(1.1, (0.26 * size.width * size.height / taken).squareRoot())
        for index in swarms.indices { swarms[index].radius *= scale }

        let x = Axis(places.voices.map(\.x), lines: places.voices.flatMap { voice in voice.lines.map { voice.x + $0.x } }, length: size.width)
        let y = Axis(places.voices.map(\.y), lines: places.voices.flatMap { voice in voice.lines.map { voice.y + $0.y } }, length: size.height)
        let spots = places.voices.map { CGPoint(x: x.place($0.x), y: y.place($0.y)) }
        separate(spots, in: size)
        for index in swarms.indices {
            let voice = places.voices[index]
            let offsets = voice.lines.map { CGPoint(x: x.scale * $0.x, y: y.scale * $0.y) }
            draw(index, offsets, durations: voice.lines.map(\.duration), share: voice.speech / most, in: size)
        }
        settle(in: size)
        for index in swarms.indices {
            let center = swarms[index].center
            swarms[index].delay = hypot((center.x / size.width - 0.5) * 2, (center.y / size.height - 0.5) * 2) * 0.28
        }
    }

    /// One direction of the map: what lies how far apart, as it is, with a little of the order mixed in, so that a
    /// voice far out doesn't push all others into one spot.
    private struct Axis {
        var scale: CGFloat
        private var known: [(value: Double, place: CGFloat)] = []

        init(_ voices: [Double], lines: [Double], length: CGFloat) {
            let sorted = lines.sorted()
            var least = voices.min() ?? 0, greatest = voices.max() ?? 0
            if sorted.count > 8 {
                least = min(least, sorted[sorted.count / 20])
                greatest = max(greatest, sorted[sorted.count - 1 - sorted.count / 20])
            }
            let room = length - 2 * VoiceSwarms.margin
            guard greatest - least > 1e-6 else {
                scale = 0
                known = [(0, length / 2)]
                return
            }
            scale = room / (greatest - least)
            let order = voices.sorted()
            for (rank, value) in order.enumerated() {
                let exact = (value - least) / (greatest - least)
                let even = order.count > 1 ? Double(rank) / Double(order.count - 1) : exact
                known.append((value, VoiceSwarms.margin + room * (exact * 0.7 + even * 0.3)))
            }
        }

        func place(_ value: Double) -> CGFloat { known.first { $0.value >= value }?.place ?? known.last?.place ?? 0 }
    }

    /// Every circle where its voice lies, or as close to that as the others let it.
    private mutating func separate(_ spots: [CGPoint], in size: CGSize) {
        var centers = spots
        for round in 0..<400 {
            // At first they are drawn to their places; in the end only the distance counts.
            let pull = round < 250 ? 0.06 : 0
            for index in centers.indices {
                centers[index].x += (spots[index].x - centers[index].x) * pull
                centers[index].y += (spots[index].y - centers[index].y) * pull
            }
            var moved = false
            for first in centers.indices {
                for second in centers.indices where second > first {
                    var dx = centers[second].x - centers[first].x, dy = centers[second].y - centers[first].y
                    var distance = hypot(dx, dy)
                    let missing = swarms[first].radius + swarms[second].radius + Self.gap - distance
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
                let edge = swarms[index].radius + 4
                centers[index].x = min(max(centers[index].x, edge), size.width - edge)
                centers[index].y = min(max(centers[index].y, edge), size.height - edge)
            }
            if round >= 250, !moved { break }
        }
        for index in swarms.indices { swarms[index].center = centers[index] }
    }

    /// The voice's lines around its circle, each in its direction and about as far out as it is unlike the others.
    private mutating func draw(_ index: Int, _ offsets: [CGPoint], durations: [Double], share: Double, in size: CGSize) {
        guard !offsets.isEmpty else { return }
        let radius = swarms[index].radius, center = swarms[index].center
        let usual = max(offsets.map { hypot($0.x, $0.y) }.sorted()[offsets.count / 2], 0.01)
        // A very even voice would hide behind its circle, a very uneven one fill the map.
        let stretch = min(max(usual, radius * 0.9), radius * 2.6) / usual
        let shown = min(offsets.count, 9 + Int(22 * pow(share, 0.4)))
        // Spread over all of them, so the dots shown first are as wide about as the rest.
        let isFirst = Set((0..<shown).map { $0 * offsets.count / shown })
        for (number, offset) in offsets.enumerated() {
            let dot = 1.8 + min(durations[number], 20) / 20 * 2
            let away = hypot(offset.x, offset.y)
            // Out from under the circle, the further ones hardly.
            let edge = radius + dot + 2
            let distance = hypot(away * stretch, edge)
            let angle = away < 0.01 ? Double(number) * 2.4 : atan2(offset.y, offset.x)
            var place = CGPoint(x: distance * cos(angle), y: distance * sin(angle))
            // What lies outside comes closer, each a little differently, so they don't line up at the edge.
            let room = min(
                place.x == 0 ? 1 : ((place.x > 0 ? size.width - center.x : center.x) - 5) / abs(place.x),
                place.y == 0 ? 1 : ((place.y > 0 ? size.height - center.y : center.y) - 5) / abs(place.y)
            )
            if room < 1 {
                let inward = max(distance * room * (0.72 + 0.28 * abs(sin(Double(number) * 12.9))), min(edge, distance * room))
                place = CGPoint(x: inward * cos(angle), y: inward * sin(angle))
            }
            swarms[index].dots.append(Dot(offset: place, radius: dot, likeness: 1 / (1 + away / usual * 0.8), isExtra: !isFirst.contains(number)))
        }
    }

    /// Between two dots, and between a dot and a circle.
    static let dotGap: CGFloat = 3

    /// Dots that mingle lie side by side, each whole, and none under a circle.
    private mutating func settle(in size: CGSize) {
        let shown = swarms.indices.flatMap { swarm in swarms[swarm].dots.indices.filter { !swarms[swarm].dots[$0].isExtra }.map { (swarm, $0) } }
        var points = shown.map { swarm, dot in
            CGPoint(x: swarms[swarm].center.x + swarms[swarm].dots[dot].offset.x, y: swarms[swarm].center.y + swarms[swarm].dots[dot].offset.y)
        }
        let radii = shown.map { swarms[$0].dots[$1].radius }
        Self.moveApart(&points, radii: radii, circles: swarms.map { ($0.center, $0.radius) }, gap: Self.dotGap) { point, radius in
            CGPoint(x: min(max(point.x, radius + 2), size.width - radius - 2), y: min(max(point.y, radius + 2), size.height - radius - 2))
        }
        var drawn: [(place: CGPoint, radius: CGFloat)] = []
        for ((swarm, dot), point) in zip(shown, points) {
            swarms[swarm].dots[dot].offset = CGPoint(x: point.x - swarms[swarm].center.x, y: point.y - swarms[swarm].center.y)
            // In a crowd without room for all, the last ones only come out when one looks closely.
            let radius = swarms[swarm].dots[dot].radius
            let isFree = drawn.allSatisfy { abs($0.place.x - point.x) > 9 || hypot($0.place.x - point.x, $0.place.y - point.y) >= $0.radius + radius }
                && swarms.allSatisfy { hypot($0.center.x - point.x, $0.center.y - point.y) >= $0.radius + radius }
            if isFree { drawn.append((point, radius)) } else { swarms[swarm].dots[dot].isExtra = true }
        }
        for index in swarms.indices {
            let distances = swarms[index].dots.filter { !$0.isExtra }.map { hypot($0.offset.x, $0.offset.y) }.sorted()
            guard !distances.isEmpty else { continue }
            swarms[index].reach = max(distances[min(distances.count - 1, distances.count * 3 / 4)], swarms[index].radius)
        }
    }

    /// Moves dots that touch each other or a circle apart, each as little as it takes. `kept` brings one that left the
    /// room back in.
    fileprivate static func moveApart(
        _ points: inout [CGPoint], radii: [CGFloat], circles: [(center: CGPoint, radius: CGFloat)], gap: CGFloat, kept: (CGPoint, CGFloat) -> CGPoint
    ) {
        // From left to right, so each one only looks at those close by.
        var order = Array(points.indices)
        let widest = (radii.max() ?? 0) * 2 + gap
        for _ in 0..<80 {
            var moved = false
            order.sort { points[$0].x < points[$1].x }
            for place in order.indices {
                let first = order[place]
                var next = place
                while next + 1 < order.count {
                    next += 1
                    let second = order[next]
                    let dx = points[second].x - points[first].x, dy = points[second].y - points[first].y
                    // A little more than that: they move while this goes on.
                    if dx > widest * 1.5 { break }
                    let wanted = radii[first] + radii[second] + gap
                    guard abs(dx) < wanted, abs(dy) < wanted else { continue }
                    let distance = hypot(dx, dy)
                    guard wanted - distance > 0.15 else { continue }
                    moved = true
                    let angle = distance < 0.01 ? Double(second) * 2.4 : atan2(dy, dx), step = (wanted - distance) / 2
                    points[first].x -= cos(angle) * step
                    points[first].y -= sin(angle) * step
                    points[second].x += cos(angle) * step
                    points[second].y += sin(angle) * step
                }
            }
            for index in points.indices {
                points[index] = kept(points[index], radii[index])
                for circle in circles {
                    let dx = points[index].x - circle.center.x, dy = points[index].y - circle.center.y
                    let distance = hypot(dx, dy), wanted = circle.radius + radii[index] + gap
                    guard wanted - distance > 0.15 else { continue }
                    moved = true
                    let angle = distance < 0.01 ? Double(index) * 2.4 : atan2(dy, dx)
                    points[index] = CGPoint(x: circle.center.x + cos(angle) * wanted, y: circle.center.y + sin(angle) * wanted)
                }
            }
            if !moved { return }
        }
    }

    /// The voice under the pointer, or close by.
    static func nearest(to location: CGPoint, in swarms: [Swarm]) -> Swarm? {
        var best: (swarm: Swarm, distance: CGFloat)?
        for swarm in swarms {
            let distance = hypot(swarm.center.x - location.x, swarm.center.y - location.y) - swarm.radius
            let limit: CGFloat = swarm.meetingId == nil ? 22 : 5
            if distance <= limit, distance < best?.distance ?? .infinity { best = (swarm, distance) }
        }
        return best?.swarm
    }
}

extension VoiceSwarms.Swarm {
    /// Where all the person's dots go when one looks closely, seen from the circle's middle and before `zoom` enlarges
    /// them: in the same directions, as far apart as before, and all of them in the room beside the words.
    func closeUp(_ zoom: SwarmZoom, in size: CGSize) -> [CGPoint] {
        let room = SwarmZoom.room(in: size) / zoom.scale, gap = VoiceSwarms.dotGap / zoom.scale
        let usual = max(reach, radius + 1)
        var points = dots.map { dot in
            let distance = hypot(dot.offset.x, dot.offset.y), edge = radius + dot.radius + gap
            // The further out, the closer together, so that nobody's furthest line decides how small the rest is.
            let away = edge + max(room - dot.radius - edge, 0) * tanh(max(distance - radius, 0) / max(usual - radius, 1) * 0.8)
            return distance < 0.01 ? CGPoint(x: away, y: 0) : CGPoint(x: dot.offset.x / distance * away, y: dot.offset.y / distance * away)
        }
        VoiceSwarms.moveApart(&points, radii: dots.map(\.radius), circles: [(.zero, radius)], gap: gap) { point, radius in
            let distance = hypot(point.x, point.y), most = room - radius
            return distance <= most ? point : CGPoint(x: point.x / distance * most, y: point.y / distance * most)
        }
        return points
    }
}
