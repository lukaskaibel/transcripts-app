import Foundation

/// Short pieces of speech the voice separation made a voice of their own.
///
/// "Ja, genau", said into a bad line or over someone else, often ends up as another speaker next to the person who said
/// it. A few seconds never sound as much like someone as half an hour does, so the similarity an automatic name needs is
/// out of reach for them, however clear it is who it was. What tells is the lead: the piece sounds like one person and
/// like nobody else. Such pieces join that person by themselves, as recognised speech that can be sent back.
public enum VoiceFragments {
    /// A voice with less speech than this is judged as a fragment.
    public static let maximumSpeech: Double = 60
    /// Less than this is not worth a question: the voice keeps its label and can still be named.
    public static let minimumAskedSpeech: Double = 10
    /// A voice needs this much speech to compare fragments with it.
    static let minimumVoiceSpeech: Double = 15
    /// Sounding this much like two people of the meeting at once is two people talking at once.
    static let overlapSimilarity: Float = 0.5

    /// A voice of the fragment's own meeting.
    struct Voice {
        var personId: String
        var embedding: [Float]
    }

    /// Who of the meeting's `voices` a fragment is, or nil when that isn't clear. `elsewhere` is how much it sounds like
    /// the people the app knows who don't speak in the meeting: if it may be one of them, it is nobody's here.
    static func owner(of embedding: [Float], voices: [Voice], elsewhere: [VoiceMatch], thresholds: VoiceThresholds) -> VoiceMatch? {
        let scored = voices.map { VoiceMatch(personId: $0.personId, similarity: VoiceMath.cosine(embedding, $0.embedding), meetings: 1) }
            .sorted(by: VoiceMatch.better)
        guard let best = scored.first, best.similarity >= thresholds.fragment else { return nil }
        if let next = scored.first(where: { $0.personId != best.personId }), best.similarity - next.similarity < thresholds.fragmentMargin { return nil }
        let speaking = Set(voices.map(\.personId))
        if let other = elsewhere.filter({ !speaking.contains($0.personId) }).map(\.similarity).max(), best.similarity - other < thresholds.margin { return nil }
        return best
    }

    /// Whether a line of a fragment is clearly someone else of the meeting than the fragment's owner.
    static func isSomeoneElse(_ embedding: [Float], than owner: String, voices: [Voice], thresholds: VoiceThresholds) -> Bool {
        let own = voices.filter { $0.personId == owner }.map { VoiceMath.cosine(embedding, $0.embedding) }.max() ?? 0
        let other = voices.filter { $0.personId != owner }.map { VoiceMath.cosine(embedding, $0.embedding) }.max() ?? 0
        return other >= thresholds.fragment - 0.1 && other - own >= thresholds.fragmentMargin
    }

    /// The named voices of a meeting a fragment can be compared with. The user's microphone only counts in a room, where
    /// everyone is on it: in a call, what the others' track has is not the user.
    static func voices(of speakers: [MeetingSpeaker], for fragment: MeetingSpeaker) -> [Voice] {
        speakers.compactMap { speaker in
            guard speaker.key != fragment.key, let personId = speaker.personId, let data = speaker.embedding,
                  speaker.talkTime >= minimumVoiceSpeech, !speaker.isMe || speaker.channel == fragment.channel else { return nil }
            return Voice(personId: personId, embedding: [Float](embeddingData: data))
        }
    }
}

extension VoiceThresholds {
    /// How much a fragment must sound like a voice of its meeting …
    var fragment: Float { suggestion - 0.1 }
    /// … and how much more than like the other voices there.
    var fragmentMargin: Float { margin + 0.07 }
    /// How much a fragment must sound like someone who has no other voice in the meeting: more, as their voice comes
    /// from other days and microphones …
    var fragmentElsewhere: Float { suggestion + 0.05 }
    /// … with nobody else anywhere near.
    static let fragmentElsewhereMargin: Float = 0.3

    /// Whether the best match is clear enough to name a voice with this much speech without asking. `speaking` are the
    /// people with another voice in the meeting; whether a fragment is one of them is judged line by line instead (see
    /// `VoiceRecheck.joinFragments`).
    func isClear(_ matches: [VoiceMatch], speech: Double, speaking: Set<String>) -> Bool {
        guard let best = matches.first else { return false }
        let runnerUp = matches.dropFirst().first?.similarity
        if best.similarity >= automatic, best.similarity - (runnerUp ?? 0) >= margin { return true }
        // A lead needs someone to be ahead of.
        guard speech < VoiceFragments.maximumSpeech, !speaking.contains(best.personId), let runnerUp else { return false }
        return best.similarity >= fragmentElsewhere && best.similarity - runnerUp >= Self.fragmentElsewhereMargin
    }
}

extension MeetingSpeaker {
    /// Whether a voice without a name is worth a question. A few seconds that sound like nobody in particular, or like
    /// two people at once, are not; a voice someone called by name is, however short.
    public func isWorthAsking(among speakers: [MeetingSpeaker]) -> Bool {
        guard needsReview, talkTime >= 4 else { return false }
        if assignment == .suggested, !SpeakerIdentifier.isVoiceReason(suggestionReason) { return true }
        guard talkTime >= VoiceFragments.minimumAskedSpeech else { return false }
        guard talkTime < VoiceFragments.maximumSpeech, let embedding else { return true }
        let vector = [Float](embeddingData: embedding)
        let alike = VoiceFragments.voices(of: speakers, for: self).filter { VoiceMath.cosine(vector, $0.embedding) >= VoiceFragments.overlapSimilarity }
        return Set(alike.map(\.personId)).count < 2
    }
}
