import Foundation
import Testing
@testable import TranscriptsKit

struct TalkTests {
    private let people = [
        "anna": Person(id: "anna", name: "Anna Weber"),
        "tom": Person(id: "tom", name: "Thomas Klein"),
    ]

    private func speaker(_ key: String, _ personId: String? = nil, talk: Double) -> MeetingSpeaker {
        MeetingSpeaker(meetingId: "m", key: key, label: "Sprecher 1", personId: personId, talkTime: talk)
    }

    private func shares(_ speakers: [MeetingSpeaker]) -> [TalkShare] {
        TalkShare.of(speakers) { $0.flatMap { people[$0] } }
    }

    @Test func theSharesAreOfEverythingSaid() {
        let shares = shares([speaker("me", talk: 100), speaker("S1", "anna", talk: 250), speaker("S2", "tom", talk: 150)])
        #expect(shares.map(\.id) == ["anna", "tom", "me"])
        #expect(shares.map(\.share) == [0.5, 0.3, 0.2])
        #expect(shares.last?.kind == .me(name: Strings.me))
    }

    @Test func aPersonWithTwoVoicesIsOneCircle() {
        let shares = shares([speaker("S1", "anna", talk: 60), speaker("S2", "tom", talk: 100), speaker("S3", "anna", talk: 90)])
        #expect(shares.map(\.name) == ["Anna Weber", "Thomas Klein"])
        #expect(shares.first?.share == 0.6)
    }

    @Test func scrapsOfUnknownVoicesAreLeftOut() {
        let shares = shares([speaker("S1", "anna", talk: 50), speaker("S2", talk: 3), speaker("S3", talk: 50), speaker("S4", "tom", talk: 2), speaker("me", talk: 0)])
        #expect(shares.map(\.id) == ["S3", "anna", "tom"] || shares.map(\.id) == ["anna", "S3", "tom"])
        #expect(TalkShare.of([]) { _ in nil }.isEmpty)
    }

    @Test(arguments: [
        [1], [0.65, 0.35], [0.5, 0.5], [0.42, 0.31, 0.27], [0.72, 0.28, 0.001], [0.46, 0.22, 0.14, 0.13, 0.04],
        [0.27, 0.19, 0.19, 0.18, 0.14, 0.01, 0.01], [0.32, 0.2, 0.16, 0.11, 0.1, 0.08, 0.03, 0, 0], Array(repeating: 1 / 14, count: 14),
    ] as [[Double]], [CGSize(width: 44, height: 44), CGSize(width: 168, height: 92)])
    func theCirclesFillTheBoxWithoutTouching(shares: [Double], box: CGSize) {
        let layout = BubbleLayout(shares, in: box, gap: 2)
        #expect(layout.bubbles.count == shares.count)
        #expect(layout.size.width <= box.width + 0.01 && layout.size.height <= box.height + 0.01)
        #expect(layout.size.width > box.width - 0.01 || layout.size.height > box.height - 0.01)
        for (index, bubble) in layout.bubbles.enumerated() {
            #expect(bubble.diameter > 3)
            #expect(bubble.center.x - bubble.diameter / 2 > -0.01 && bubble.center.x + bubble.diameter / 2 < layout.size.width + 0.01)
            #expect(bubble.center.y - bubble.diameter / 2 > -0.01 && bubble.center.y + bubble.diameter / 2 < layout.size.height + 0.01)
            for other in layout.bubbles[(index + 1)...] {
                let distance = hypot(bubble.center.x - other.center.x, bubble.center.y - other.center.y)
                #expect(distance >= (bubble.diameter + other.diameter) / 2 + 1.99)
            }
        }
    }

    @Test func theAreaIsTheShare() {
        // Without a gap the circles are exactly as large as the shares say.
        let layout = BubbleLayout([0.6, 0.3, 0.1], in: CGSize(width: 100, height: 100), gap: 0)
        let areas = layout.bubbles.map { $0.diameter * $0.diameter }
        #expect(abs(areas[0] / areas[1] - 2) < 0.001)
        #expect(abs(areas[0] / areas[2] - 6) < 0.001)
    }

    @Test func aMeetingOfTwoHasNoHugeCircles() {
        let layout = BubbleLayout([0.6, 0.4], in: CGSize(width: 168, height: 92), gap: 3, largest: 62)
        #expect(layout.bubbles[0].diameter <= 62.01)
    }
}
