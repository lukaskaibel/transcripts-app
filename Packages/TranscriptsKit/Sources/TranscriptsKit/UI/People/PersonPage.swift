import SwiftUI

/// The voices that wait for a name, in one box: how many, whom they sound like, and a click that goes through them.
struct UnnamedVoicesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let reviews = model.reviews
        Button { model.startNaming() } label: {
            // Beside the text on the Mac's wide page, below it on iPhone and iPad, where it would squeeze the text.
            let layout = Platform.isMobile ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
            layout {
                HStack(spacing: 14) {
                    AvatarStack(kinds: reviews.prefix(3).map { .unknown(label: $0.speaker.label) }, size: Platform.isMobile ? 32 : 30, ground: Theme.suggestion)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "\(reviews.count) Stimmen ohne Namen", comment: "plural: voices in a meeting nobody has named yet"))
                            .font(Platform.isMobile ? .body.weight(.medium) : .system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.text)
                        if !guesses.isEmpty {
                            Text("Vermutlich \(Strings.list(guesses))", comment: "people: whom the voices without a name probably belong to; the argument is a list of first names")
                                .font(Platform.isMobile ? .subheadline : .system(size: 12.5))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                Text("Durchgehen", comment: "people: button that asks about one voice without a name after another")
                    .font(ButtonMetrics.font)
                    .foregroundStyle(Theme.onColor)
                    .padding(.horizontal, ButtonMetrics.padding)
                    .frame(minHeight: ButtonMetrics.height + 4)
                    .frame(maxWidth: Platform.isMobile ? .infinity : nil)
                    .background(Capsule().fill(Theme.accentFill))
                    .fixedSize(horizontal: !Platform.isMobile, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.suggestion))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PlainPressStyle())
        .help("Eine Stimme nach der anderen anhören und benennen")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("people.nameAll")
        .debugFrame("people.nameAll")
    }

    /// First names of whom the app thinks they are, each once, at most four.
    private var guesses: [String] {
        var names: [String] = []
        for review in model.reviews {
            let name = review.suggestedPerson?.name ?? review.speaker.suggestedName ?? review.guesses.compactMap { model.person($0) }.first?.name
            guard let first = name?.split(separator: " ").first.map(String.init), !names.contains(first) else { continue }
            names.append(first)
        }
        return Array(names.prefix(4))
    }
}

/// A person in the list: who, and how much the app has heard from them.
struct PersonRow: View {
    let stats: PersonStats

    var body: some View {
        HStack(spacing: 12) {
            Avatar(kind: stats.person.isMe ? .me(name: stats.person.name) : .person(name: stats.person.name), size: Platform.isMobile ? 36 : 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(stats.person.name)
                        .font(Platform.isMobile ? .body.weight(.medium) : .system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if stats.person.isMe { Text(Strings.me).foregroundStyle(Theme.textTertiary) }
                }
                Text(details)
                    .font(Platform.isMobile ? .subheadline : .system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Platform.isMobile ? 11 : 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("person-\(stats.person.id)")
    }

    private var details: String {
        var parts = [String(localized: "\(stats.meetings) Meetings", comment: "plural: meetings")]
        if stats.talkTime > 0 { parts.append(TimeFormat.duration(stats.talkTime)) }
        if let last = stats.lastSeen { parts.append(Self.day(last)) }
        return parts.joined(separator: ", ")
    }
}

extension PersonRow {
    /// The day for the middle of a sentence, where "today" is no heading.
    static func day(_ date: Date) -> String {
        let day = TimeFormat.compactDay(date)
        return Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date) ? day.lowercased() : day
    }
}

/// A person as one page, made like a meeting's: the name, a sentence about them, their voice to listen to, and the
/// meetings they were in. The Mac, iPhone and iPad put it into their own scroll views; what is seldom needed (merging,
/// forgetting the voice, deleting) is in the menu of the page's toolbar.
struct PersonPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let stats: PersonStats
    /// The panel with the voice's parts is open.
    @Binding var showsVoice: Bool
    var openMeeting: (String) -> Void

    @State private var meetings: [Meeting] = []

    var body: some View {
        let person = stats.person
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: compact ? 8 : 20) {
                VStack(alignment: .leading, spacing: 5) {
                    PersonName(person: person).accessibilityIdentifier("person.name")
                    sentence
                    PersonVoiceButton(personId: person.id)
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                        .padding(.top, 11)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PersonSwarm(person: person, size: compact ? CGSize(width: 130, height: 130) : CGSize(width: 210, height: 160))
            }
            .padding(.bottom, 22)
            HomeHeading(title: String(localized: "Meetings")).padding(.bottom, 4)
            ForEach(meetings.compactMap { model.row(for: $0.id) }) { row in
                PageRow { openMeeting(row.id) } label: {
                    HomeRow(row: row, time: TimeFormat.compactDay(row.meeting.startedAt), model: model)
                }
                .debugFrame("person.meeting.\(row.id)")
            }
            if meetings.isEmpty {
                Text("Noch keinem Meeting zugeordnet.").font(.small).foregroundStyle(Theme.textTertiary).padding(.vertical, 6)
            }
            if let email = person.email {
                Text(email)
                    .font(.small)
                    .foregroundStyle(Theme.textTertiary)
                    .textSelection(.enabled)
                    .padding(.top, 28)
            }
        }
        .foregroundStyle(Theme.text)
        .task(id: "\(person.id)\(stats.meetings)") { meetings = (try? model.database.meetings(of: person.id)) ?? [] }
        .onDisappear { if model.player.stopAt != nil { model.player.stop() } }
    }

    /// "4 Meetings, 38 min gesprochen, zuletzt heute", and what is worth a look in their voice.
    private var sentence: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(facts).foregroundStyle(Theme.textSecondary)
            if let notice {
                LinkedSentence(text: notice, links: [SentenceLink(text: notice, id: "person.voice")]) { _, _ in showsVoice = true }
            }
        }
        .font(Platform.isMobile ? .subheadline : .system(size: 14))
        .fixedSize(horizontal: false, vertical: true)
        .popover(isPresented: $showsVoice, arrowEdge: .bottom) {
            PersonVoicePanel(person: stats.person)
        }
    }

    private var facts: String {
        var parts = [String(localized: "\(stats.meetings) Meetings", comment: "plural: meetings")]
        if stats.talkTime > 0 { parts.append(String(localized: "\(TimeFormat.duration(stats.talkTime)) gesprochen", comment: "how long a person spoke, e.g. 42 min")) }
        if let last = stats.lastSeen {
            parts.append(String(localized: "zuletzt \(PersonRow.day(last))", comment: "last heard on a day: today, yesterday, a weekday or a date"))
        }
        return parts.joined(separator: ", ")
    }

    /// Two voices under one name, or lines that sound like someone else.
    private var notice: String? {
        guard let profile = model.voiceLibrary.profiles[stats.person.id] else { return nil }
        if profile.possibleSplit != nil {
            return String(localized: "Klingt nach zwei Personen", comment: "a person's page: two clearly different voices go by this name")
        }
        let lines = profile.groups.filter { !$0.isTrusted && model.soundsLike($0, of: profile) != nil }.reduce(0) { $0 + $1.members.count }
        return lines > 0 ? String(localized: "\(lines) Zeilen klingen nach jemand anderem", comment: "plural: a person's page, lines given to them that sound like someone else") : nil
    }
}

extension AppModel {
    /// Someone else a part of a person's voice sounds like, which hints that it is theirs.
    func soundsLike(_ group: VoiceProfile.Group, of profile: VoiceProfile) -> Person? {
        guard let best = voiceLibrary.rank(group.centroid, excluding: [profile.personId]).first,
              best.similarity >= settings.voiceStrictness.thresholds.suggestion else { return nil }
        return person(best.personId)
    }
}

/// The name in large letters: a double click changes it, and a tap on iPhone and iPad.
private struct PersonName: View {
    @Environment(AppModel.self) private var model
    let person: Person
    @State private var draft = ""

    var body: some View {
        if Platform.isMobile {
            TextField("Name", text: $draft, axis: .vertical)
                .font(.pageTitle)
                .lineLimit(1...3)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onChange(of: person.name, initial: true) { draft = person.name }
                .onChange(of: draft) { _, text in
                    // The field can grow, so Return would only add a line.
                    guard text.contains("\n") else { return }
                    draft = text.replacingOccurrences(of: "\n", with: "")
                    Self.endEditing()
                    save()
                }
                .onDisappear(perform: save)
        } else {
            EditableText(text: person.name, font: .pageTitle) { model.rename(person, to: $0) }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func save() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return draft = person.name }
        if name != person.name { model.rename(person, to: name) }
    }

    private static func endEditing() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

/// What can be done with a person, in the menu of their page.
struct PersonMenuItems: View {
    @Environment(AppModel.self) private var model
    let stats: PersonStats
    @Binding var showsVoice: Bool
    /// They were merged into someone else.
    var merged: (Person) -> Void
    var onDelete: () -> Void

    var body: some View {
        Button(String(localized: "Stimmproben …", comment: "menu: the parts of a person's voice, to listen to and to give to someone else"), systemImage: "waveform") { showsVoice = true }
            .disabled(model.voiceLibrary.profiles[stats.person.id]?.samples.isEmpty != false)
        if !stats.person.isMe {
            Menu(String(localized: "Zusammenführen mit", comment: "menu: merge this person with another entry of the same person; a list of people follows"), systemImage: "arrow.triangle.merge") {
                ForEach(model.people.filter { $0.id != stats.person.id && !$0.isMe }) { other in
                    Button(other.name) {
                        merged(other)
                        model.merge(stats.person, into: other)
                    }
                }
            }
        }
        Button("Stimme vergessen", systemImage: "waveform.slash") { model.forgetVoice(of: stats.person) }
            .disabled(stats.voiceSamples == 0)
            .help("Die App lernt nicht mehr aus dem, was diese Person gesagt hat; die Zuordnungen in Meetings bleiben.")
        if !stats.person.isMe {
            Divider()
            Button("Löschen …", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}
