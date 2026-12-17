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

    @Test(arguments: [(1, 1), (2, 0), (7, 3), (13, 8), (24, 8)], [CGSize(width: 640, height: 270), CGSize(width: 350, height: 270)])
    func everyoneIsSeen(count: (people: Int, unknown: Int), size: CGSize) {
        for seed in 1...5 {
            let swarms = VoiceSwarms(crowd(count.people, unknown: count.unknown, seed: seed), in: size).swarms
            #expect(swarms.count == count.people + count.unknown)
            let box = CGRect(origin: .zero, size: size)
            for (index, swarm) in swarms.enumerated() {
                #expect(box.insetBy(dx: swarm.radius, dy: swarm.radius).contains(swarm.center))
                // Dots may mingle, as the voices do, but no circle covers another.
                for other in swarms[(index + 1)...] {
                    #expect(hypot(swarm.center.x - other.center.x, swarm.center.y - other.center.y) > swarm.radius + other.radius)
                }
                for dot in swarm.dots {
                    #expect(box.contains(CGPoint(x: swarm.center.x + dot.offset.x, y: swarm.center.y + dot.offset.y)))
                }
            }
        }
    }

    @Test func whoSpokeMoreIsLarger() {
        let swarms = VoiceSwarms(crowd(13, unknown: 0), in: CGSize(width: 640, height: 270)).swarms
        #expect(zip(swarms, swarms.dropFirst()).allSatisfy { $0.radius >= $1.radius })
        #expect(swarms[0].radius > swarms[12].radius * 1.7)
        #expect(swarms[0].dots.count { !$0.isExtra } > swarms[8].dots.count { !$0.isExtra })
    }

    @Test func alikeVoicesMingleAndOthersStayApart() {
        func lines(_ count: Int) -> [VoicePlaces.Line] { (0..<count).map { .init(x: cos(Double($0)) * 0.12, y: sin(Double($0)) * 0.2, duration: 5) } }
        let voices = [("a", -0.9, -0.7), ("b", -0.75, -0.6), ("c", 0.9, 0.8)].map {
            VoicePlaces.Voice(id: $0.0, x: $0.1, y: $0.2, speech: 1000, lines: lines(40))
        }
        let swarms = VoiceSwarms(VoicePlaces(voices: voices), in: CGSize(width: 640, height: 270)).swarms
        func distance(_ a: Int, _ b: Int) -> CGFloat { hypot(swarms[a].center.x - swarms[b].center.x, swarms[a].center.y - swarms[b].center.y) }
        #expect(distance(0, 1) < distance(0, 2) / 2)
        #expect(distance(1, 2) > swarms[1].reach + swarms[2].reach)
    }

    @Test(arguments: [640.0, 350.0])
    func goingCloserPutsThePersonBesideTheWords(width: Double) {
        let size = CGSize(width: width, height: 270)
        for swarm in VoiceSwarms(crowd(13, unknown: 0), in: size).swarms {
            let zoom = SwarmZoom(on: swarm, in: size)
            let place = zoom.place(swarm.center)
            #expect(abs(place.x - width * SwarmZoom.side(for: width)) < 0.01 && abs(place.y - 135) < 0.01)
            #expect(zoom.scale > 1)
            // Their circle ends before the words begin.
            #expect(place.x + swarm.radius * zoom.scale < width * SwarmZoom.side(for: width) * 2)
        }
    }

    @Test(arguments: [640.0, 350.0])
    func noDotCoversAnotherOrHidesUnderACircle(width: Double) {
        for seed in 1...5 {
            let swarms = VoiceSwarms(crowd(13, unknown: 8, seed: seed), in: CGSize(width: width, height: 270)).swarms
            let dots = swarms.flatMap { swarm in
                swarm.dots.filter { !$0.isExtra }.map { (place: CGPoint(x: swarm.center.x + $0.offset.x, y: swarm.center.y + $0.offset.y), radius: $0.radius) }
            }
            var covered = 0
            for (index, dot) in dots.enumerated() {
                for other in dots[(index + 1)...] where hypot(dot.place.x - other.place.x, dot.place.y - other.place.y) < dot.radius + other.radius { covered += 1 }
                for swarm in swarms where hypot(dot.place.x - swarm.center.x, dot.place.y - swarm.center.y) < swarm.radius + dot.radius { covered += 1 }
            }
            #expect(covered == 0)
            #expect(dots.count > (width > 500 ? 150 : 100))
        }
    }

    @Test(arguments: [640.0, 350.0])
    func closeUpAllDotsFitAroundTheirCircle(width: Double) {
        let size = CGSize(width: width, height: 270)
        for swarm in VoiceSwarms(crowd(13, unknown: 0), in: size).swarms {
            let zoom = SwarmZoom(on: swarm, in: size), points = swarm.closeUp(zoom, in: size)
            #expect(points.count == swarm.dots.count)
            for (point, dot) in zip(points, swarm.dots) {
                let distance = hypot(point.x, point.y)
                #expect(distance + dot.radius <= SwarmZoom.room(in: size) / zoom.scale + 0.5)
                #expect(distance - dot.radius >= swarm.radius)
            }
        }
    }

    @Test func voicesAtTheSamePlaceMoveApart() {
        let voices = (0..<4).map { VoicePlaces.Voice(id: "\($0)", x: 0, y: 0, speech: 100) }
        let swarms = VoiceSwarms(VoicePlaces(voices: voices), in: CGSize(width: 640, height: 270)).swarms
        #expect(Set(swarms.map { "\($0.center)" }).count == 4)
    }

    @Test func aBoxWithoutRoomShowsNothing() {
        #expect(VoiceSwarms(crowd(3, unknown: 0), in: .zero).swarms.isEmpty)
        #expect(VoiceSwarms(VoicePlaces(voices: []), in: CGSize(width: 640, height: 270)).swarms.isEmpty)
    }

    @Test func thePointerFindsTheVoiceBesideIt() {
        let swarms = VoiceSwarms(crowd(5, unknown: 0), in: CGSize(width: 640, height: 270)).swarms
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
