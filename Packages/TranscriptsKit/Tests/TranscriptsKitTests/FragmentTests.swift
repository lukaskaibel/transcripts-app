import Foundation
import Testing
@testable import TranscriptsKit

private func voice(_ seed: Int) -> [Float] {
    var generator = SeededGenerator(seed: UInt64(seed) &+ 7000)
    return VoiceMath.normalized((0..<256).map { _ in Float.random(in: -1...1, using: &generator) })
}

/// A line that sounds `alike` like a voice; a short answer is about 0.6 alike, not enough for a name by itself.
private func line(of base: [Float], alike: Float, seed: Int) -> [Float] {
    let noise = voice(seed + 90_000)
    return VoiceMath.normalized(zip(base, noise).map { $0 * alike + $1 * sqrt(1 - alike * alike) })
}

@Suite struct FragmentTests {
    let anna = voice(1), jonas = voice(2), paula = voice(3)

    /// Anna and Jonas talk; S3 is a few short lines with a voice of their own.
    private func meeting(fragment: [(voice: [Float], alike: Float, seconds: Double)], speaker: MeetingSpeaker? = nil) throws -> AppDatabase {
        let database = try AppDatabase.inMemory()
        for (id, name) in [("anna", "Anna"), ("jonas", "Jonas"), ("paula", "Paula")] { try database.save(Person(id: id, name: name)) }
        // Paula is known from another meeting.
        try database.save(Meeting(id: "earlier", title: "Planning", status: .ready))
        try database.replaceTranscript(meetingId: "earlier", segments: (0..<5).map {
            Segment(meetingId: "earlier", speakerKey: "S1", channel: .system, start: Double($0) * 10, end: Double($0) * 10 + 8, text: "Paula \($0)", embedding: line(of: paula, alike: 0.9, seed: 300 + $0).embeddingData)
        }, speakers: [MeetingSpeaker(meetingId: "earlier", key: "S1", label: "Sprecher 1", personId: "paula", assignment: .confirmed)])
        try database.save(Meeting(id: "a", title: "Sync", status: .ready))
        var segments: [Segment] = []
        for index in 0..<6 {
            segments.append(Segment(meetingId: "a", speakerKey: "S1", channel: .system, start: Double(index) * 20, end: Double(index) * 20 + 8, text: "Anna \(index)", embedding: line(of: anna, alike: 0.9, seed: index).embeddingData))
            segments.append(Segment(meetingId: "a", speakerKey: "S2", channel: .system, start: Double(index) * 20 + 10, end: Double(index) * 20 + 18, text: "Jonas \(index)", embedding: line(of: jonas, alike: 0.9, seed: 50 + index).embeddingData))
        }
        var start = 200.0
        for (index, part) in fragment.enumerated() {
            segments.append(Segment(meetingId: "a", speakerKey: "S3", channel: .system, start: start, end: start + part.seconds, text: "Kurz \(index)", embedding: line(of: part.voice, alike: part.alike, seed: 100 + index).embeddingData))
            start += 10
        }
        try database.replaceTranscript(meetingId: "a", segments: segments, speakers: [
            MeetingSpeaker(meetingId: "a", key: "S1", label: "Sprecher 1", personId: "anna", assignment: .confirmed),
            MeetingSpeaker(meetingId: "a", key: "S2", label: "Sprecher 2", personId: "jonas", assignment: .confirmed),
            speaker ?? MeetingSpeaker(meetingId: "a", key: "S3", label: "Sprecher 3"),
        ])
        try database.writer.write { try AppDatabase.refreshSpeakers($0, meetingId: "a") }
        return database
    }

    private func settle(_ database: AppDatabase) throws -> MeetingDetail {
        for _ in 0..<2 {
            let library = VoiceLibrary(samples: try database.voiceSamples())
            try VoiceRecheck.run(database: database, library: library, thresholds: .standard)
            try VoiceRecheck.joinFragments(database: database, library: library, thresholds: .standard)
        }
        return try #require(try database.detail(of: "a"))
    }

    @Test func aFewSecondsJoinThePersonTheyClearlySoundLike() throws {
        let database = try meeting(fragment: [(anna, 0.62, 3), (anna, 0.6, 2)])
        let detail = try settle(database)
        let joined = detail.segments.filter { $0.text.hasPrefix("Kurz") }
        #expect(joined.allSatisfy { $0.speakerKey == "S1" && $0.placement == .app && $0.movedFromKey == "S3" })
        #expect(detail.speaker(for: "S3") == nil)
        // They add to Anna's voice as recognised speech only.
        #expect(try database.voiceSamples().filter { sample in joined.contains { $0.id == sample.segmentId } }.allSatisfy { $0.source == .automatic })

        // Sent back, they stay away.
        try database.returnMovedLines(joined.compactMap(\.id), in: "a")
        let after = try settle(database)
        #expect(after.segments.filter { $0.text.hasPrefix("Kurz") }.allSatisfy { $0.speakerKey != "S1" })
    }

    @Test func aMixedFragmentIsTakenApartLineByLine() throws {
        let detail = try settle(try meeting(fragment: [(anna, 0.5, 4), (anna, 0.5, 4), (jonas, 0.6, 1.5)]))
        #expect(detail.segments.first { $0.text == "Kurz 0" }?.speakerKey == "S1")
        #expect(detail.segments.first { $0.text == "Kurz 1" }?.speakerKey == "S1")
        #expect(detail.segments.first { $0.text == "Kurz 2" }?.speakerKey == "S2")
    }

    @Test func aStrangerJoinsNobody() throws {
        let database = try meeting(fragment: [(voice(9), 0.9, 8), (voice(9), 0.9, 6)])
        let detail = try settle(database)
        #expect(detail.segments.filter { $0.text.hasPrefix("Kurz") }.allSatisfy { $0.speakerKey == "S3" })
        // Fourteen seconds of somebody new are worth asking about.
        #expect(try database.voiceReviews().map(\.speaker.key) == ["S3"])
    }

    @Test func someoneKnownFromOtherMeetingsIsNamedByTheirLead() throws {
        let detail = try settle(try meeting(fragment: [(paula, 0.68, 5), (paula, 0.68, 4)]))
        let speaker = try #require(detail.speaker(for: "S3"))
        #expect(speaker.personId == "paula" && speaker.assignment == .automatic)
        #expect(speaker.confidence < Double(VoiceThresholds.standard.automatic))
    }

    @Test func whatWasSaidAndRejectedCounts() throws {
        // Somebody introduced themselves in it.
        let introduced = MeetingSpeaker(meetingId: "a", key: "S3", label: "Sprecher 3", assignment: .suggested, suggestedName: "Miriam", suggestionReason: "„Hier ist Miriam.“")
        #expect(try settle(try meeting(fragment: [(anna, 0.62, 3), (anna, 0.6, 2)], speaker: introduced)).speaker(for: "S3")?.suggestedName == "Miriam")
        // The user said it isn't Anna.
        let rejected = MeetingSpeaker(meetingId: "a", key: "S3", label: "Sprecher 3", rejectedPersonIds: ["anna"])
        #expect(try settle(try meeting(fragment: [(anna, 0.62, 3), (anna, 0.6, 2)], speaker: rejected)).speaker(for: "S3") != nil)
    }

    @Test func onlyVoicesWorthItAreAskedAbout() {
        let others = [
            MeetingSpeaker(meetingId: "a", key: "S1", label: "Sprecher 1", personId: "anna", assignment: .automatic, talkTime: 100, embedding: anna.embeddingData),
            MeetingSpeaker(meetingId: "a", key: "S2", label: "Sprecher 2", personId: "jonas", assignment: .automatic, talkTime: 100, embedding: jonas.embeddingData),
        ]
        func speaker(_ seconds: Double, _ embedding: [Float]) -> MeetingSpeaker {
            MeetingSpeaker(meetingId: "a", key: "S3", label: "Sprecher 3", talkTime: seconds, embedding: embedding.embeddingData)
        }
        #expect(!speaker(8, voice(9)).isWorthAsking(among: others))
        #expect(speaker(12, voice(9)).isWorthAsking(among: others))
        // Two people talking at once.
        let both = VoiceMath.normalized(zip(anna, jonas).map { $0 + $1 })
        #expect(!speaker(20, both).isWorthAsking(among: others))
        #expect(speaker(90, both).isWorthAsking(among: others))
        // Called by name, a short voice is asked about.
        var named = speaker(5, voice(9))
        named.assignment = .suggested
        named.suggestedName = "Miriam"
        named.suggestionReason = "Anna: „Danke, Miriam.“"
        #expect(named.isWorthAsking(among: others))
    }

    @Test func theUserIsAVoiceOfTheRoomButNotOfTheCall() {
        let me = MeetingSpeaker(meetingId: "a", key: "me", label: "Ich", personId: "me", assignment: .confirmed, talkTime: 100, embedding: anna.embeddingData, channel: .microphone)
        var fragment = MeetingSpeaker(meetingId: "a", key: "S3", label: "Sprecher 3", channel: .system)
        #expect(VoiceFragments.voices(of: [me], for: fragment).isEmpty)
        fragment.channel = .microphone
        #expect(VoiceFragments.voices(of: [me], for: fragment).map(\.personId) == ["me"])
    }
}

@Suite struct AttendeeTests {
    let people = [
        Person(id: "me", name: "Lukas Muster", isMe: true), Person(id: "anna", name: "Anna"),
        Person(id: "jonas", name: "Jonas Weber"), Person(id: "joerg", name: "Jörg"),
    ]

    private func person(_ name: String, _ email: String? = nil) -> String? {
        Attendee(name: name, email: email).person(among: people)?.id
    }

    @Test func guestsAreFoundByAddressAndFirstName() {
        #expect(person("anna.berger@example.com", "anna.berger@example.com") == "anna")
        #expect(person("anna@example.com") == "anna")
        #expect(person("Berger, Anna", "a.berger@example.com") == "anna")
        #expect(person("joerg.klein@example.com") == "joerg")
        #expect(person("jonas@example.com") == "jonas")
        #expect(person("jonas.weber@example.com") == "jonas")
        // Another Jonas, and a family name that is someone's first name.
        #expect(person("jonas.schmidt@example.com") == nil)
        #expect(person("paul.anna@example.com") == nil)
        #expect(person("a.anna@example.com") == nil)
        // Nobody finds the user among the others.
        #expect(person("lukas.muster@example.com") == nil)
    }

    @Test func aFirstNameTwoPeopleShareFindsNobody() {
        let two = [Person(id: "a", name: "Anna"), Person(id: "b", name: "Anna Weber")]
        #expect(Attendee(name: "anna@example.com").person(among: two) == nil)
        #expect(Attendee(name: "anna.weber@example.com").person(among: two)?.id == "b")
    }

    @Test func theUserIsNoGuest() {
        #expect(Attendee(name: "lukas.muster@example.com").isUser(people[0]))
        #expect(!Attendee(name: "lukas.klein@example.com").isUser(people[0]))
        #expect(!Attendee(name: "lukas.klein@example.com").isUser(Person(id: "me", name: "Lukas", isMe: true)))
        let guests = [Attendee(name: "lukas.muster@example.com"), Attendee(name: "anna.berger@example.com"), Attendee(name: "anna@example.org"), Attendee(name: "miriam.vogt@example.com", email: "miriam.vogt@example.com")]
        #expect(InvitedPerson.all(guests, people: people).map(\.name) == ["Anna", "Miriam Vogt"])
    }

    @Test func theOnlyOtherGuestIsSuggestedByName() {
        func decide(_ guest: String) -> IdentityDecision? {
            SpeakerIdentifier(library: VoiceLibrary(), people: people, attendees: [Attendee(name: guest), Attendee(name: "lukas.muster@example.com")], thresholds: .standard) { $0 }
                .decide(voices: [VoiceToName(key: "S1", embedding: nil, talkTime: 60)], guesses: [:])["S1"]
        }
        #expect(decide("anna.berger@example.com")?.suggestedPersonId == "anna")
        #expect(decide("miriam.vogt@example.com")?.suggestedName == "Miriam Vogt")
    }
}
