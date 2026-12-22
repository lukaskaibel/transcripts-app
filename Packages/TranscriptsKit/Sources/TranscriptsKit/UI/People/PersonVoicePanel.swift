import SwiftUI

/// The parts of a person's voice, in a panel like those that name voices: each can be played and given to whom it
/// belongs, and lines that shouldn't count can be left out.
struct PersonVoicePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let person: Person

    /// The part someone else is being picked for, as it was when asked about.
    private struct Moving {
        var group: VoiceProfile.Group
        var profile: VoiceProfile
    }

    @State private var moving: Moving?
    @State private var height: CGFloat = 200

    private static let outliersShown = 30

    var body: some View {
        Group {
            if let moving { picker(moving) } else { list }
        }
        .modifier(FlowPanel(isLarge: moving != nil))
        .onDisappear { if model.player.stopAt != nil { model.player.stop() } }
    }

    private func picker(_ moving: Moving) -> some View {
        PersonPicker(
            choices: model.choices(for: moving.group, of: moving.profile), excluded: person.id, back: { self.moving = nil }, close: { dismiss() },
            choose: { choice in
                switch choice.kind {
                case .person(let person): model.move(moving.group, of: moving.profile, to: person.id)
                case .newPerson(let name, _): model.move(moving.group, of: moving.profile, toNewPersonNamed: name)
                }
                self.moving = nil
            },
            extras: [.init(title: String(localized: "Nicht für die Stimme verwenden"), systemImage: "nosign") {
                model.setIgnored(moving.group, of: moving.profile, ignored: true)
                self.moving = nil
            }]
        )
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlowHeader(title: person.isMe ? String(localized: "Deine Stimme", comment: "title: the parts of the user's own voice")
                       : String(localized: "Stimme von \(person.firstName)", comment: "title: the parts of a person's voice")) { dismiss() }
            if Platform.isMobile {
                rows
            } else {
                ScrollView { rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(height, 420))
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let profile = model.voiceLibrary.profiles[person.id], !profile.samples.isEmpty {
            let trusted = profile.groups.filter(\.isTrusted), outliers = profile.groups.filter { !$0.isTrusted }
            VStack(alignment: .leading, spacing: 0) {
                if let split = profile.possibleSplit {
                    Text("\(name(of: split.0, among: trusted)) und \(name(of: split.1, among: trusted)) klingen deutlich verschieden. Wenn das zwei Personen sind, gib eine davon an die richtige weiter.")
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                }
                ForEach(trusted) { group in row(group, of: profile, title: name(of: group.id, among: trusted)) }
                if !outliers.isEmpty {
                    HomeHeading(title: String(localized: "Klingt anders", comment: "heading over a person's lines that don't sound like the rest"))
                        .padding(.top, 14)
                        .padding(.bottom, 2)
                    ForEach(outliers.prefix(Self.outliersShown)) { group in
                        row(group, of: profile, title: group.members.count == 1 ? String(localized: "Einzelne Zeile") : String(localized: "\(group.members.count) Zeilen", comment: "plural: lines of a voice"))
                    }
                    if outliers.count > Self.outliersShown {
                        Text(String(localized: "und \(outliers.count - Self.outliersShown) weitere", comment: "plural: more lines than the list shows")).font(.small).foregroundStyle(Theme.textTertiary).padding(.top, 4)
                    }
                }
                if !profile.ignored.isEmpty {
                    HStack(spacing: 12) {
                        words(String(localized: "Nicht verwendet"), String(localized: "\(profile.ignored.count) Zeilen", comment: "plural: lines of a voice"))
                        Button("Wieder verwenden") {
                            model.setLinesIgnored(profile.ignored.compactMap { profile.samples[$0].segmentId }, ignored: false)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                    }
                    .frame(minHeight: Platform.isMobile ? 60 : 48)
                    .padding(.top, 8)
                }
            }
        } else {
            Text(person.isMe
                ? "Deine Stimme lernt die App aus deinem Mikrofon, sobald du in einem Meeting gesprochen hast."
                : "Noch keine Stimme. Ordne \(person.firstName) in einem Meeting zu, dann erkennt die App die Stimme wieder.")
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ group: VoiceProfile.Group, of profile: VoiceProfile, title: String) -> some View {
        let lines = group.members.map { profile.samples[$0] }
        let other = model.soundsLike(group, of: profile)
        return HStack(spacing: 12) {
            PlayDot(sample: lines.filter { $0.meetingId != nil && $0.start != nil && $0.source != .legacy }.max { $0.duration < $1.duration })
            words(title, other.map { $0.isMe ? String(localized: "klingt wie dir") : String(localized: "klingt wie \($0.name)") } ?? detail(group, lines))
            if let other {
                Button(other.isMe ? String(localized: "Zu dir", comment: "button: give these lines to you") : String(localized: "Zu \(other.firstName)", comment: "button: give these lines to this person")) {
                    model.move(group, of: profile, to: other.id)
                }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
                .help("Diese Zeilen \(other.name) zuordnen, in jedem Meeting")
            }
            ChangeButton(help: String(localized: "Gehört jemand anderem, oder nicht verwenden")) { moving = Moving(group: group, profile: profile) }
        }
        .frame(minHeight: Platform.isMobile ? 60 : 48)
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Platform.isMobile ? .body.weight(.medium) : .system(size: 14, weight: .medium)).lineLimit(1)
            Text(detail).font(.small).foregroundStyle(Theme.textSecondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "27 Zeilen, 17 min".
    private func detail(_ group: VoiceProfile.Group, _ lines: [VoiceSample]) -> String {
        let length = TimeFormat.duration(group.speech + group.recognizedSpeech)
        guard lines.count > 1, group.isTrusted else { return length }
        return [String(localized: "\(lines.count) Zeilen", comment: "plural: lines of a voice"), length].joined(separator: ", ")
    }

    private func name(of groupId: Int, among trusted: [VoiceProfile.Group]) -> String {
        guard trusted.count > 1, let index = trusted.firstIndex(where: { $0.id == groupId }) else { return String(localized: "Stimme") }
        return String(localized: "Stimme \(index + 1)", comment: "one of several voices the app hears under one person's name, numbered")
    }
}

extension AppModel {
    /// Everyone a part of a person's voice could belong to: whom it sounds like first, then by name.
    func choices(for group: VoiceProfile.Group, of profile: VoiceProfile) -> [PersonChoice] {
        let likely = soundsLike(group, of: profile)
        let others = people.filter { !$0.isMe && $0.id != profile.personId }
        return others.filter { $0.id == likely?.id }.map { PersonChoice(kind: .person($0), note: String(localized: "klingt ähnlich", comment: "how much an unknown voice sounds like this person")) }
            + others.filter { $0.id != likely?.id }.map { PersonChoice(kind: .person($0)) }
    }
}

/// The round button that gives a voice, or a part of one, to someone else.
struct ChangeButton: View {
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.text.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .help(help)
        .accessibilityLabel("Andere Person")
    }
}

/// Plays one line of a voice.
struct PlayDot: View {
    @Environment(AppModel.self) private var model
    var meetingId: String?
    var start: Double?
    var end: Double?

    init(sample: VoiceSample?) {
        meetingId = sample?.meetingId
        start = sample?.start
        end = sample.flatMap { sample in sample.start.map { $0 + min(sample.duration, 12) } }
    }

    private var playable: Bool {
        guard let meetingId, start != nil else { return false }
        return AudioArchiver.hasAudio(meetingId: meetingId)
    }

    private var isPlaying: Bool {
        model.player.isPlaying && model.player.meetingId == meetingId && model.player.stopAt == end && end != nil
    }

    var body: some View {
        Button {
            guard let meetingId, let start, let end else { return }
            if isPlaying {
                model.player.toggle()
            } else {
                Task { await model.player.play(meetingId: meetingId, from: start, until: end) }
            }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: Platform.isMobile ? 13 : 10))
                .foregroundStyle(Theme.text)
                .frame(width: Platform.isMobile ? 36 : 30, height: Platform.isMobile ? 36 : 30)
                .background(Circle().fill(Theme.control))
                .contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .disabled(!playable)
        .opacity(playable ? 1 : 0.4)
        .help("Anhören")
        .accessibilityLabel("Anhören")
    }
}
