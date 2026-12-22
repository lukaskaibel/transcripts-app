import SwiftUI

/// Someone a voice, or a few lines, could belong to.
struct PersonChoice: Identifiable, Equatable {
    enum Kind: Equatable {
        case person(Person)
        case newPerson(name: String, email: String?)
    }

    /// Why the app thinks of them: something that was said, or the voice itself.
    struct Reason: Hashable {
        var systemImage: String
        var text: String
    }

    var kind: Kind
    /// A few words beside the name in a list: "eingeladen", "klingt ähnlich".
    var note: String?
    /// The app's own guess, with its reasons.
    var isGuess = false
    var reasons: [Reason] = []

    var id: String {
        switch kind {
        case .person(let person): person.id
        case .newPerson(let name, _): "new:\(name)"
        }
    }

    var name: String {
        switch kind {
        case .person(let person): person.name
        case .newPerson(let name, _): name
        }
    }

    var firstName: String {
        name.split(separator: " ").first.map(String.init) ?? name
    }
}

extension AppModel {
    /// Everyone a voice could be: the app's guesses first (with why), then the invitees, then everyone else by name.
    /// Without a speaker, for a few lines: the same without guesses.
    func choices(for speaker: MeetingSpeaker?, in detail: MeetingDetail) -> [PersonChoice] {
        var result: [PersonChoice] = []
        var listed = Set<String>()
        let matches: [String: VoiceMatch] = speaker?.embedding.map { data in
            Dictionary(voiceLibrary.rank([Float](embeddingData: data), excludingMeeting: detail.meeting.id).map { ($0.personId, $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        func sounds(_ personId: String) -> String? {
            guard let value = matches[personId]?.similarity, value >= 0.45 else { return nil }
            return value >= 0.72 ? String(localized: "klingt sehr ähnlich", comment: "how much an unknown voice sounds like this person") : (value >= 0.55 ? String(localized: "klingt ähnlich", comment: "how much an unknown voice sounds like this person") : String(localized: "klingt etwas ähnlich", comment: "how much an unknown voice sounds like this person"))
        }
        if let speaker, speaker.personId == nil {
            for personId in speaker.guesses(among: detail.speakers) {
                guard let person = person(personId) ?? detail.people[personId], listed.insert(person.id).inserted else { continue }
                var reasons = personId == speaker.suggestedPersonId ? Self.reasons(of: speaker) : []
                if !reasons.contains(where: { $0.systemImage == "waveform" }), let match = matches[personId], match.similarity >= 0.55 {
                    reasons.append(.init(systemImage: "waveform", text: Strings.reason(SpeakerIdentifier.voiceReason(match))))
                }
                result.append(PersonChoice(kind: .person(person), note: sounds(personId), isGuess: true, reasons: reasons))
            }
            if speaker.suggestedPersonId == nil, let name = speaker.suggestedName {
                let attendee = detail.meeting.attendees.first { $0.personName == name || $0.name == name }
                listed.insert("new:\(name)")
                result.append(PersonChoice(kind: .newPerson(name: name, email: attendee?.email), note: String(localized: "neu", comment: "a person not known yet"), isGuess: true, reasons: Self.reasons(of: speaker)))
            }
        }
        for invitee in InvitedPerson.all(detail.meeting.attendees, people: people) {
            if let person = invitee.person {
                guard listed.insert(person.id).inserted else { continue }
                result.append(PersonChoice(kind: .person(person), note: String(localized: "eingeladen", comment: "the person was invited to the meeting")))
            } else if listed.insert(invitee.id).inserted {
                result.append(PersonChoice(kind: .newPerson(name: invitee.name, email: invitee.email), note: String(localized: "eingeladen · neu", comment: "the person was invited to the meeting and is not known yet")))
            }
        }
        for person in people where !person.isMe && listed.insert(person.id).inserted {
            result.append(PersonChoice(kind: .person(person), note: sounds(person.id)))
        }
        return result
    }

    /// The stored reason for a suggestion, part by part.
    private static func reasons(of speaker: MeetingSpeaker) -> [PersonChoice.Reason] {
        (speaker.suggestionReason ?? "").components(separatedBy: " · ").filter { !$0.isEmpty }.map { part in
            let symbol = SpeakerIdentifier.isVoiceReason(part) ? "waveform" : (part == SpeakerIdentifier.calendarReason ? "calendar" : "quote.bubble")
            return .init(systemImage: symbol, text: Strings.reason(part))
        }
    }

    /// Gives a voice to whoever was picked.
    func assign(_ speaker: MeetingSpeaker, to choice: PersonChoice) {
        switch choice.kind {
        case .person(let person): person.isMe ? assignToMe(speaker) : assign(speaker, to: person.id)
        case .newPerson(let name, let email): assign(speaker, toNewPersonNamed: name, email: email)
        }
    }

    /// Gives a few lines of a meeting to whoever was picked.
    func assignLines(_ segmentIds: [Int64], in meetingId: String, to choice: PersonChoice) {
        switch choice.kind {
        case .person(let person): assignLines(segmentIds, in: meetingId, to: person.id)
        case .newPerson(let name, let email): assignLines(segmentIds, in: meetingId, toNewPersonNamed: name, email: email)
        }
    }
}

/// "Wer ist das?": a field that finds a person or takes a new name, and everyone it could be below it.
struct PersonPicker: View {
    @Environment(AppModel.self) private var model
    var choices: [PersonChoice]
    /// Whose voice it is now, where it is someone's: not among the answers.
    var excluded: String?
    /// Leads back to the question, where there is one.
    var back: (() -> Void)?
    var close: () -> Void
    var choose: (PersonChoice) -> Void
    /// For a voice: nobody worth a name, or the name it has comes off.
    var nobody: (title: String, action: () -> Void)?
    /// What else can be done with it.
    var extras: [Extra] = []

    struct Extra: Identifiable {
        var title: String
        var systemImage: String
        var action: () -> Void
        var id: String { systemImage }
    }

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The people who match what was typed, and the typed name itself as someone new.
    private var found: [PersonChoice] {
        let choices = choices.filter { excluded == nil || $0.id != excluded }
        guard !text.isEmpty else { return choices }
        let matches = choices.filter { $0.name.localizedCaseInsensitiveContains(text) }
        guard !choices.contains(where: { $0.name.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else { return matches }
        return matches + [PersonChoice(kind: .newPerson(name: text, email: nil), note: String(localized: "neu", comment: "a person not known yet"))]
    }

    var body: some View {
        let found = found
        VStack(alignment: .leading, spacing: 12) {
            FlowHeader(title: String(localized: "Wer ist das?"), back: back, close: close)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
                TextField(String(localized: "Name suchen oder neu", comment: "naming a voice: field that finds a person or takes a new name"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .onSubmit { pick(found) }
                    .onKeyPress(.downArrow) { move(1, in: found) }
                    .onKeyPress(.upArrow) { move(-1, in: found) }
                    .accessibilityIdentifier("person.search")
            }
            .font(Platform.isMobile ? .body : .system(size: 14))
            .padding(.horizontal, 12)
            .frame(height: Platform.isMobile ? 44 : 34)
            .background(Capsule().fill(Theme.text.opacity(0.07)))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(found.enumerated()), id: \.element.id) { index, choice in
                            row(choice, active: index == highlighted && (focused || !text.isEmpty))
                                .id(choice.id)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: Platform.isMobile ? nil : min(CGFloat(max(found.count, 1)) * 38, 266))
                .onChange(of: highlighted) { _, index in
                    if found.indices.contains(index) { proxy.scrollTo(found[index].id) }
                }
            }
            if text.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    if let me = model.me, me.id != excluded {
                        extra(String(localized: "Das bin ich"), "person") { choose(PersonChoice(kind: .person(me))) }
                    }
                    if let nobody { extra(nobody.title, "person.slash", action: nobody.action) }
                    ForEach(extras) { item in extra(item.title, item.systemImage, action: item.action) }
                }
            }
        }
        .onAppear { if !Platform.isMobile { focused = true } }
        .onChange(of: query) { highlighted = 0 }
    }

    private func row(_ choice: PersonChoice, active: Bool) -> some View {
        Button { choose(choice) } label: {
            HStack(spacing: 10) {
                Avatar(kind: .person(name: choice.name), size: Platform.isMobile ? 32 : 24)
                Text(choice.name).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if let note = choice.note {
                    Text(note).font(.small).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .font(Platform.isMobile ? .body : .system(size: 14))
            .padding(.horizontal, 8)
            .frame(height: Platform.isMobile ? 50 : 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active && !Platform.isMobile ? Theme.text.opacity(0.07) : .clear))
            .hoverFill(radius: 10, fill: Theme.text.opacity(0.05))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityIdentifier("person.\(choice.name)")
        .debugFrame("person.\(choice.name)")
    }

    private func extra(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: Platform.isMobile ? 32 : 24).foregroundStyle(Theme.textSecondary)
                Text(title).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
            }
            .font(Platform.isMobile ? .body : .system(size: 14))
            .padding(.horizontal, 8)
            .frame(height: Platform.isMobile ? 48 : 34)
            .hoverFill(radius: 10, fill: Theme.text.opacity(0.05))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
    }

    private func pick(_ found: [PersonChoice]) {
        guard found.indices.contains(highlighted) else { return }
        choose(found[highlighted])
    }

    private func move(_ offset: Int, in found: [PersonChoice]) -> KeyPress.Result {
        highlighted = min(max(highlighted + offset, 0), max(found.count - 1, 0))
        return .handled
    }
}

/// The top of a panel about voices: back where it leads somewhere, the title, and the button that closes it.
struct FlowHeader: View {
    var title: String
    /// Small and grey, where the question below is what matters.
    var isQuiet = false
    var back: (() -> Void)?
    var skip: (() -> Void)?
    var close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let back { round("chevron.left", Text("Zurück"), action: back).accessibilityIdentifier("voices.back") }
            Text(title)
                .font(isQuiet ? (Platform.isMobile ? .subheadline : .system(size: 13)) : (Platform.isMobile ? .title2.bold() : .system(size: 17, weight: .bold)))
                .foregroundStyle(isQuiet ? Theme.textSecondary : Theme.text)
                .lineLimit(1)
                .accessibilityAddTraits(isQuiet ? [] : .isHeader)
            Spacer(minLength: 8)
            if let skip {
                Button("Überspringen", action: skip)
                    .buttonStyle(PlainPressStyle())
                    .font(Platform.isMobile ? .subheadline : .system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .help("Diese Stimme überspringen (→)")
            }
            round("xmark", Text("Schließen"), action: close)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("voices.close")
        }
        .frame(minHeight: 28)
    }

    private func round(_ symbol: String, _ label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Platform.isMobile ? 14 : 11, weight: .bold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: Platform.isMobile ? 32 : 26, height: Platform.isMobile ? 32 : 26)
                .background(Circle().fill(Theme.text.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(label)
    }
}
