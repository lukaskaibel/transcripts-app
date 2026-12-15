import Foundation

/// Finding the people the app knows among a calendar event's guests.
///
/// Calendars often know a guest by address only ("anna.berger@example.com"), while people are mostly saved the way
/// they are called in the call ("Anna"). Both say the same first name, so that is enough as long as it fits one
/// person; a second name that differs ("Anna Weber") is somebody else.
extension Attendee {
    /// The guest's name as one would write it: "Anna Berger" for "anna.berger@example.com" and for "Berger, Anna".
    public var personName: String {
        if name.contains("@") {
            let parts = Self.words(localPart(of: name)).filter { $0.count >= 2 }
            return parts.isEmpty ? name : parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        let parts = name.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty ? "\(parts[1]) \(parts[0])" : name
    }

    /// The known person this guest is: by address, by full name, or by a first name that only one person has.
    public func person(among people: [Person]) -> Person? {
        let others = people.filter { !$0.isMe }
        if let same = others.first(where: hasAddress) ?? others.first(where: hasName) { return same }
        let sameFirstName = others.filter(hasFirstName)
        return sameFirstName.count == 1 ? sameFirstName[0] : nil
    }

    /// Whether the guest is the user, who may be invited under an address the calendar doesn't know as theirs. A first
    /// name alone doesn't say so: a colleague may share it.
    public func isUser(_ me: Person) -> Bool {
        hasAddress(me) || (Self.words(me.name).count >= 2 && hasName(me))
    }

    private func hasAddress(_ person: Person) -> Bool {
        guard let email = email?.lowercased(), let other = person.email?.lowercased() else { return false }
        return email == other
    }

    private func hasName(_ person: Person) -> Bool {
        if name.lowercased() == person.name.lowercased() { return true }
        let wanted = Self.words(person.name)
        let own = Self.words(personName)
        // "Anna Maria Berger" is Anna Berger; a single name is compared as a first name.
        return wanted.count >= 2 && wanted.allSatisfy { word in own.contains { Self.same($0, word) } }
    }

    private func hasFirstName(_ person: Person) -> Bool {
        let wanted = Self.words(person.name)
        let own = Self.words(personName)
        guard let first = own.first, let wantedFirst = wanted.first, first.count >= 2, Self.same(first, wantedFirst) else { return false }
        // "a.berger@" gives no first name: "berger" must not pass for one.
        if name.contains("@"), let start = Self.words(localPart(of: name)).first, start.count < 2 { return false }
        return wanted.count == 1 || own.count == 1
    }

    private func localPart(of address: String) -> String {
        String(address.prefix { $0 != "@" })
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }

    /// Addresses have no umlauts or accents: "joerg" and "jorg" are Jörg.
    private static func same(_ a: String, _ b: String) -> Bool {
        !spellings(a).isDisjoint(with: spellings(b))
    }

    private static func spellings(_ word: String) -> Set<String> {
        let written = ["ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss", "ø": "oe", "å": "aa"].reduce(word) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return Set([word, written].map { $0.folding(options: .diacriticInsensitive, locale: nil) })
    }
}

/// A guest to offer as the name of a voice: somebody known, or a new person.
public struct InvitedPerson: Identifiable, Equatable, Sendable {
    public var name: String
    public var email: String?
    /// The known person, or nil for somebody new.
    public var person: Person?

    public var id: String { person?.id ?? "new:\(name)" }

    /// The guests of a meeting, each person once (a calendar may list someone under two addresses), without the user.
    public static func all(_ attendees: [Attendee], people: [Person]) -> [InvitedPerson] {
        let me = people.first(where: \.isMe)
        var result: [InvitedPerson] = []
        for attendee in attendees where !(me.map(attendee.isUser) ?? false) {
            let person = attendee.person(among: people)
            let invited = InvitedPerson(name: person?.name ?? attendee.personName, email: attendee.email, person: person)
            if !result.contains(where: { $0.id == invited.id }) { result.append(invited) }
        }
        return result
    }
}
