import Foundation
import GRDB

/// Keeps the voices of all meetings in step with what the app knows now.
///
/// After a name was confirmed or corrected, every voice the user has not settled is judged again: an
/// automatic name that no longer holds up becomes a suggestion or is dropped, and voices that now clearly
/// sound like someone get that name. So an early mistake is not carried along: once it is corrected,
/// everything that followed from it follows the correction. Confirmed voices are never touched, and
/// suggestions that come from a spoken name stay until the user decides.
public enum VoiceRecheck {
    /// Judges every unsettled voice again; a voice that now gets the name of someone already speaking in its
    /// meeting joins their voice there. Returns how many changed.
    @discardableResult
    public static func run(database: AppDatabase, library: VoiceLibrary, thresholds: VoiceThresholds) throws -> Int {
        let (meetings, speakers, people) = try database.reader.read { db in
            (
                try Meeting.filter(Column("status") == Meeting.Status.ready.rawValue).fetchAll(db),
                try MeetingSpeaker.filter(Column("assignment") != MeetingSpeaker.Assignment.confirmed.rawValue && Column("key") != MeetingSpeaker.meKey).fetchAll(db),
                try Person.fetchAll(db)
            )
        }
        let meetingsById = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        let me = people.first(where: \.isMe)?.id
        let speakingVoices = try database.reader.read { try MeetingSpeaker.filter(Column("personId") != nil).fetchAll($0) }
        let namedByMeeting = Dictionary(grouping: speakingVoices, by: \.meetingId)
        var changes: [(before: MeetingSpeaker, after: MeetingSpeaker)] = []
        for speaker in speakers {
            guard let data = speaker.embedding, let meeting = meetingsById[speaker.meetingId] else { continue }
            let identifier = SpeakerIdentifier(library: library, people: people, attendees: meeting.attendees, thresholds: thresholds) { $0 }
            let invited = Set(meeting.attendees.compactMap { identifier.person(for: $0)?.id })
            let matches = library.rank([Float](embeddingData: data), boosted: invited, excluding: me.map { [$0] } ?? [], excludingMeeting: meeting.id)
            let named = speaker.suggestedPersonId.flatMap { id in people.first { $0.id == id }?.name } ?? speaker.suggestedName
            let speaking = Set((namedByMeeting[meeting.id] ?? []).filter { $0.key != speaker.key }.compactMap(\.personId))
            let updated = rechecked(speaker, matches: matches, thresholds: thresholds, named: named, speaking: speaking)
            if updated != speaker { changes.append((speaker, updated)) }
        }
        guard !changes.isEmpty else { return 0 }
        return try database.writer.write { db in
            var written = 0
            for change in changes {
                // Only if nobody changed the voice in the meantime (the user may just have named it).
                guard try MeetingSpeaker.fetchOne(db, key: ["meetingId": change.before.meetingId, "key": change.before.key]) == change.before else { continue }
                try change.after.update(db)
                written += 1
            }
            for meetingId in Set(changes.compactMap { $0.after.personId == nil ? nil : $0.after.meetingId }) {
                try AppDatabase.joinVoicesOfSamePerson(db, meetingId: meetingId)
            }
            return written
        }
    }

    /// One voice judged against the current matches. `named` is the name a suggestion gives: a suggestion whose quote
    /// doesn't say it (a language model may take a line of someone's own as proof that another voice is them) is no
    /// name that was said, and the voice decides. `speaking` are the people with another voice in the meeting.
    static func rechecked(_ speaker: MeetingSpeaker, matches: [VoiceMatch], thresholds: VoiceThresholds, named: String? = nil, speaking: Set<String> = []) -> MeetingSpeaker {
        let matches = matches.filter { !speaker.rejectedPersonIds.contains($0.personId) }
        guard isVotedByVoice(speaker, named: named) else {
            // A name that was said stays the suggestion; the voice may still add who else it could be.
            guard speaker.assignment == .suggested else { return speaker }
            var result = speaker
            result.candidatePersonIds = VoiceLibrary.candidates(matches, thresholds: thresholds)
            return result
        }
        var result = speaker
        let best = matches.first
        if let best, thresholds.isClear(matches, speech: speaker.talkTime, speaking: speaking) {
            result.assignment = .automatic
            result.personId = best.personId
            result.suggestedPersonId = nil
            result.suggestedName = nil
            result.suggestionReason = nil
            result.confidence = confidence(best.similarity)
            result.candidatePersonIds = []
        } else if let best, best.similarity >= thresholds.suggestion {
            result.assignment = .suggested
            result.personId = nil
            result.suggestedPersonId = best.personId
            result.suggestedName = nil
            result.suggestionReason = SpeakerIdentifier.voiceReason(best)
            result.confidence = confidence(best.similarity)
            result.candidatePersonIds = VoiceLibrary.candidates(matches, thresholds: thresholds)
        } else {
            result.assignment = .unknown
            result.personId = nil
            result.suggestedPersonId = nil
            result.suggestedName = nil
            result.suggestionReason = nil
            result.confidence = 0
            result.candidatePersonIds = VoiceLibrary.candidates(matches, thresholds: thresholds)
        }
        return result
    }

    /// Whether the voice decides who a speaker is: nobody settled it, and no name was said for it.
    static func isVotedByVoice(_ speaker: MeetingSpeaker, named: String?) -> Bool {
        switch speaker.assignment {
        case .confirmed: return false
        case .automatic, .unknown: return true
        case .suggested:
            if SpeakerIdentifier.isVoiceReason(speaker.suggestionReason) { return true }
            guard let named, let quote = SpeakerIdentifier.quote(in: speaker.suggestionReason) else { return false }
            return !SpeakerIdentifier.says(SpeakerIdentifier.spokenSentence(quote), name: named)
        }
    }

    /// A similarity as stored with a voice: to four places, so what is the same on two devices stays the same in the
    /// last bit too (iCloud sync would otherwise send the difference back and forth).
    static func confidence(_ similarity: Float) -> Double {
        (Double(min(similarity, 1)) * 10_000).rounded() / 10_000
    }

    // MARK: Fragments

    /// Gives short voices without a name to the person of their meeting they clearly sound like (see `VoiceFragments`).
    ///
    /// Judged line by line: a line that clearly is someone else in the meeting stays behind. The lines count as
    /// recognised speech and can be sent back; what the user placed, or said is not that person, stays. Returns how many
    /// voices joined someone.
    @discardableResult
    public static func joinFragments(database: AppDatabase, library: VoiceLibrary, thresholds: VoiceThresholds) throws -> Int {
        let (open, people) = try database.reader.read { db in
            (
                try MeetingSpeaker.fetchAll(db, sql: """
                    SELECT meetingSpeaker.* FROM meetingSpeaker JOIN meeting ON meeting.id = meetingSpeaker.meetingId
                    WHERE meeting.status = 'ready' AND meetingSpeaker."key" != 'me'
                      AND meetingSpeaker.assignment IN ('unknown', 'suggested') AND meetingSpeaker.talkTime < ?
                    ORDER BY meeting.startedAt, meetingSpeaker.meetingId, meetingSpeaker."key"
                    """, arguments: [VoiceFragments.maximumSpeech]),
                try Person.fetchAll(db)
            )
        }
        let me = Set(people.filter(\.isMe).map(\.id))
        var joined = 0
        for (meetingId, fragments) in Dictionary(grouping: open, by: \.meetingId).sorted(by: { $0.key < $1.key }) {
            guard let detail = try database.detail(of: meetingId) else { continue }
            for fragment in fragments {
                let named = fragment.suggestedPersonId.flatMap { id in people.first { $0.id == id }?.name } ?? fragment.suggestedName
                let lines = detail.segments.filter { $0.speakerKey == fragment.key }
                // All of its lines together: so short a voice has no main group of lines to go by.
                let heard = lines.filter { !$0.voiceIgnored }.compactMap { line in line.embedding.map { ([Float](embeddingData: $0), Float(max(line.duration, 0.5))) } }
                guard let embedding = VoiceMath.weightedMean(heard), isVotedByVoice(fragment, named: named),
                      !lines.contains(where: { $0.placement == .user }) else { continue }
                let voices = VoiceFragments.voices(of: detail.speakers, for: fragment)
                let elsewhere = library.rank(embedding, excluding: me, excludingMeeting: meetingId)
                guard let owner = VoiceFragments.owner(of: embedding, voices: voices, elsewhere: elsewhere, thresholds: thresholds),
                      !fragment.rejectedPersonIds.contains(owner.personId) else { continue }
                let theirs = lines.filter { line in
                    guard let voice = line.embedding else { return true }
                    return !VoiceFragments.isSomeoneElse([Float](embeddingData: voice), than: owner.personId, voices: voices, thresholds: thresholds)
                }
                // Only if nobody changed the voice in the meantime (the user may just have named it).
                let unchanged = try database.reader.read { try MeetingSpeaker.fetchOne($0, key: ["meetingId": meetingId, "key": fragment.key]) == fragment }
                guard !theirs.isEmpty, unchanged else { continue }
                try database.moveLines(theirs.compactMap(\.id), in: meetingId, toPerson: owner.personId, byApp: true, confidence: confidence(owner.similarity))
                joined += 1
            }
        }
        return joined
    }

    // MARK: Lines in the wrong place

    /// A move the app would make: lines of one speaker that clearly sound like someone else.
    public struct Move: Equatable, Sendable {
        public var meetingId: String
        public var segmentIds: [Int64]
        public var fromKey: String
        public var personId: String
        public var similarity: Float
    }

    /// Moves lines that clearly belong to someone else to that person, in every meeting.
    ///
    /// The voice separation now and then gives a few lines of one person to another ("Hai" says three things
    /// in Julian's voice). Such a group of lines moves when it sounds as clearly like another person as an
    /// automatic name needs, clearly more than like the speaker it is with, and unlike that speaker's main
    /// voice. Lines the user placed stay; the user's own voice and microphone are left out. Moved lines only
    /// count as recognised speech, so a wrong move can't teach the app anything, and the user can send them
    /// back. Returns how many groups moved.
    @discardableResult
    public static func moveStrayLines(database: AppDatabase, library: VoiceLibrary, thresholds: VoiceThresholds) throws -> Int {
        let moves = try strayMoves(database: database, library: library, thresholds: thresholds)
        var moved = 0
        for move in moves {
            // Only if the lines are still where they were judged.
            let still = try database.reader.read { db in
                try Segment.filter(keys: move.segmentIds).fetchAll(db).allSatisfy { $0.speakerKey == move.fromKey && $0.placement != .user }
            }
            guard still else { continue }
            try database.moveLines(move.segmentIds, in: move.meetingId, toPerson: move.personId, byApp: true, confidence: confidence(move.similarity))
            moved += 1
        }
        return moved
    }

    public static func strayMoves(database: AppDatabase, library: VoiceLibrary, thresholds: VoiceThresholds) throws -> [Move] {
        let (meetings, people) = try database.reader.read { db in
            (try Meeting.filter(Column("status") == Meeting.Status.ready.rawValue).fetchAll(db), try Person.fetchAll(db))
        }
        let me = people.first(where: \.isMe)?.id
        var moves: [Move] = []
        for meeting in meetings {
            guard let detail = try database.detail(of: meeting.id) else { continue }
            let placedByUser = Set(detail.segments.filter { $0.placement == .user }.compactMap(\.id))
            for (key, groups) in SpeakerVoices.groups(of: detail.segments) where key != MeetingSpeaker.meKey && groups.count > 1 {
                guard let speaker = detail.speaker(for: key), let main = groups.first else { continue }
                for group in groups.dropFirst() {
                    let ids = group.segmentIds.filter { !placedByUser.contains($0) }
                    let speech = detail.segments.filter { $0.id.map(ids.contains) ?? false }.reduce(0) { $0 + $1.duration }
                    guard speech >= 3, VoiceMath.cosine(group.centroid, main.centroid) < SpeakerVoices.distinctBelow else { continue }
                    let matches = library.rank(group.centroid, excluding: Set([me, speaker.personId].compactMap { $0 }), excludingMeeting: meeting.id)
                    guard let best = matches.first, best.similarity >= thresholds.automatic,
                          best.similarity - (matches.dropFirst().first?.similarity ?? 0) >= thresholds.margin else { continue }
                    let own = speaker.personId.flatMap { library.similarity(group.centroid, to: $0) } ?? 0
                    guard best.similarity - own >= thresholds.margin else { continue }
                    moves.append(Move(meetingId: meeting.id, segmentIds: ids, fromKey: key, personId: best.personId, similarity: best.similarity))
                }
            }
        }
        return moves
    }
}
