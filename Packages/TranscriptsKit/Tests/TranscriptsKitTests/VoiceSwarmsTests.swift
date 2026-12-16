import Foundation
import Testing
@testable import TranscriptsKit

struct VoiceSwarmsTests {
    /// People with very different amounts of speech, most of them sounding much alike, and voices without a name.
    private func crowd(_ people: Int, unknown: Int, seed: Int = 1) -> VoicePlaces {
        var state = UInt64(seed)
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31) * 2 - 1
        }
        let speech = [9200, 8100, 7400, 2900, 2600, 1000, 550, 330, 160, 150, 110, 70, 9].map(Double.init)
        var voices = (0..<people).map { index in
            let far = index < 3 ? 0.9 : 0.15
            return VoicePlaces.Voice(
                id: "p\(index)", x: random() * far, y: random() * far, speech: speech[index % speech.count],
                lines: (0..<min(60, 1 + Int(speech[index % speech.count] / 5))).map { _ in .init(x: random() * 0.2, y: random() * 0.1, duration: abs(random()) * 15) }
            )
        }
        voices += (0..<unknown).map { VoicePlaces.Voice(id: "u\($0)", meetingId: "m\($0)", x: random() * 0.3, y: random() * 0.3, speech: 0) }
        return VoicePlaces(voices: voices)
    }

    @Test(arguments: [(1, 1), (2, 0), (7, 3), (13, 8), (24, 8)], [CGSize(width: 640, height: 250), CGSize(width: 350, height: 250)])
    func everyoneIsSeen(count: (people: Int, unknown: Int), size: CGSize) {
        for seed in 1...5 {
            let swarms = VoiceSwarms(crowd(count.people, unknown: count.unknown, seed: seed), in: size).swarms
            #expect(swarms.count == count.people + count.unknown)
            for (index, swarm) in swarms.enumerated() {
                #expect(swarm.center.x >= swarm.reach - 0.01 && swarm.center.x <= size.width - swarm.reach + 0.01)
                #expect(swarm.center.y >= swarm.reach - 0.01 && swarm.center.y <= size.height - swarm.reach + 0.01)
                for other in swarms[(index + 1)...] {
                    // The outermost dots of two may mingle a little, the circles never touch.
                    let distance = hypot(swarm.center.x - other.center.x, swarm.center.y - other.center.y)
                    #expect(distance > swarm.reach + other.reach - 3)
                    #expect(distance > swarm.radius + other.radius)
                }
                for (number, dot) in swarm.dots.enumerated() {
                    let distance = hypot(dot.offset.x, dot.offset.y)
                    #expect(distance >= swarm.radius + dot.radius && distance <= max(swarm.reach, swarm.radius + dot.radius * 2 + 3) + 0.01)
                    for other in swarm.dots[(number + 1)...] {
                        #expect(hypot(dot.offset.x - other.offset.x, dot.offset.y - other.offset.y) >= dot.radius + other.radius + 1.49)
                    }
                }
            }
        }
    }

    @Test func whoSpokeMoreIsLarger() {
        let swarms = VoiceSwarms(crowd(13, unknown: 0), in: CGSize(width: 640, height: 250)).swarms
        #expect(zip(swarms, swarms.dropFirst()).allSatisfy { $0.radius >= $1.radius })
        #expect(swarms[0].radius == swarms[12].radius * 2)
        #expect(swarms[0].dots.count > swarms[8].dots.count)
    }

    @Test func voicesAtTheSamePlaceMoveApart() {
        let voices = (0..<4).map { VoicePlaces.Voice(id: "\($0)", x: 0, y: 0, speech: 100) }
        let swarms = VoiceSwarms(VoicePlaces(voices: voices), in: CGSize(width: 640, height: 250)).swarms
        #expect(Set(swarms.map { "\($0.center)" }).count == 4)
    }

    @Test func aBoxWithoutRoomShowsNothing() {
        #expect(VoiceSwarms(crowd(3, unknown: 0), in: .zero).swarms.isEmpty)
        #expect(VoiceSwarms(VoicePlaces(voices: []), in: CGSize(width: 640, height: 250)).swarms.isEmpty)
    }

    @Test func thePointerFindsTheVoiceBesideIt() {
        let swarms = VoiceSwarms(crowd(5, unknown: 0), in: CGSize(width: 640, height: 250)).swarms
        for swarm in swarms {
            #expect(VoiceSwarms.nearest(to: CGPoint(x: swarm.center.x + swarm.radius, y: swarm.center.y), in: swarms)?.id == swarm.id)
        }
        #expect(VoiceSwarms.nearest(to: CGPoint(x: -50, y: -50), in: swarms) == nil)
    }

    @Test func peopleStandWhereTheirVoicesLie() {
        func vector(_ a: Float, _ b: Float) -> [Float] { VoiceMath.normalized([a, b, 0.1, 0.1]) }
        let library = VoiceLibrary(voices: [
            "anna": [vector(1, 0), vector(1, 0.05), vector(1, -0.05)],
            "tom": [vector(0, 1), vector(0.05, 1), vector(-0.05, 1)],
        ])
        let people = [Person(id: "anna", name: "Anna Weber"), Person(id: "tom", name: "Thomas Klein"), Person(id: "new", name: "Ohne Stimme")]
        let places = VoicePlaces(library: library, people: people, reviews: [])
        #expect(places.voices.map(\.id) == ["anna", "tom"])
        #expect(places.voices.map(\.speech) == [30, 30])
        #expect(places.voices.allSatisfy { $0.lines.count == 3 })
        #expect(hypot(places.voices[0].x - places.voices[1].x, places.voices[0].y - places.voices[1].y) > 1)
    }
}
