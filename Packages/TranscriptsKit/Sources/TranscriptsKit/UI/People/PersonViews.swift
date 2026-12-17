import SwiftUI

/// A voice that waits for a name: listen to it, see where it was heard, and say who it is.
struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let review: VoiceReview
    @State private var naming = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if isPlaying {
                    model.player.pause()
                } else if let start = review.speaker.sampleStart, let end = review.speaker.sampleEnd {
                    Task { await model.player.play(meetingId: review.speaker.meetingId, from: start, until: end) }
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
            .help("Stimmprobe anhören")
            .accessibilityLabel("Stimmprobe anhören")
            .disabled(review.speaker.sampleStart == nil || !AudioArchiver.hasAudio(meetingId: review.speaker.meetingId))

            Button {
                model.select(review.speaker.meetingId)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(guess.map { String(localized: "Vermutlich \($0)", comment: "a voice without a name in the list: whom the app thinks it is") } ?? review.speaker.displayLabel)
                        .font(Platform.isMobile ? .body.weight(.medium) : .system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text("\(review.meetingTitle), \(TimeFormat.compactDay(review.meetingDate))", comment: "under a voice: the meeting it was heard in and its day")
                        .font(Platform.isMobile ? .subheadline : .system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPressStyle())
            .help("Meeting öffnen")
            .accessibilityHint("Meeting öffnen")

            Button("Zuordnen") { naming = true }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
                .debugFrame("review.assign.\(review.speaker.key)")
                .popover(isPresented: $naming, arrowEdge: .bottom) {
                    VoicesFlow(meetingId: review.speaker.meetingId, start: .speaker(review.speaker.key))
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
        }
        .padding(.vertical, Platform.isMobile ? 11 : 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review-\(review.id)")
    }

    private var isPlaying: Bool {
        model.player.isPlaying && model.player.meetingId == review.speaker.meetingId && model.player.stopAt != nil
    }

    private var guess: String? {
        review.suggestedPerson?.name ?? review.speaker.suggestedName ?? review.guesses.compactMap { model.person($0) }.first?.name
    }
}

/// A person in the list: who, how much the app has heard from them, and how well it knows their voice.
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
            VoiceQualityBars(quality: stats.voiceQuality)
        }
        .padding(.vertical, Platform.isMobile ? 11 : 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("person-\(stats.person.id)")
    }

    private var details: String {
        var parts = [String(localized: "\(stats.meetings) Meetings", comment: "plural: meetings")]
        if stats.talkTime > 0 { parts.append(TimeFormat.duration(stats.talkTime)) }
        if let last = stats.lastSeen { parts.append(TimeFormat.compactDay(last)) }
        return parts.joined(separator: ", ")
    }
}

/// One person: rename, see their meetings, merge with a duplicate, forget their voice, delete.
struct PersonSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let personId: String
    @State private var name = ""
    @State private var meetings: [Meeting] = []
    @State private var confirmDelete = false
    @State private var contentHeight: CGFloat = 400

    private var stats: PersonStats? { model.peopleStats.first { $0.person.id == personId } }

    /// The screen's height less room for the window's title and the sheet's buttons.
    static var maximumContentHeight: CGFloat {
        #if os(macOS)
        min(720, (NSScreen.main?.visibleFrame.height ?? 800) - 200)
        #else
        .infinity
        #endif
    }

    var body: some View {
        if let stats {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            Avatar(kind: stats.person.isMe ? .me(name: stats.person.name) : .person(name: stats.person.name), size: 36)
                            TextField("Name", text: $name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 18, weight: .semibold))
                                .onSubmit(save)
                        }
                        Text(Self.summary(stats))
                            .font(.small)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, 8)

                        VoiceProfileSection(person: stats.person)
                            .padding(.top, 20)

                        Text("Meetings").font(.smallSemibold).foregroundStyle(Theme.textSecondary).padding(.top, 20)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(meetings) { meeting in
                                Button {
                                    save()
                                    model.select(meeting.id)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(meeting.title).lineLimit(1)
                                        Spacer()
                                        Text(TimeFormat.shortDate(meeting.startedAt)).font(.small).foregroundStyle(Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(height: 28)
                                    .hoverFill(radius: 6)
                                }
                                .buttonStyle(PlainPressStyle())
                            }
                            if meetings.isEmpty {
                                Text("Noch keinem Meeting zugeordnet.").font(.small).foregroundStyle(Theme.textTertiary).padding(.vertical, 6)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .padding(24)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                // As tall as the content, but never taller than the screen: the buttons below stay in reach.
                .frame(height: min(max(contentHeight, 200), Self.maximumContentHeight))

                Rectangle().fill(Theme.rowSeparator).frame(height: 1)
                HStack(spacing: 8) {
                    if !stats.person.isMe {
                        Menu("Zusammenführen …") {
                            ForEach(model.people.filter { $0.id != personId && !$0.isMe }) { other in
                                Button(other.name) {
                                    model.merge(stats.person, into: other)
                                    dismiss()
                                }
                            }
                        }
                        .fixedSize()
                        .help("Für doppelte Einträge derselben Person")
                    }
                    Button("Stimme vergessen") { model.forgetVoice(of: stats.person) }
                        .fixedSize()
                        .disabled(stats.voiceSamples == 0)
                        .help("Die App lernt nicht mehr aus dem, was diese Person gesagt hat; die Zuordnungen in Meetings bleiben.")
                    Spacer()
                    if !stats.person.isMe {
                        Button("Löschen …", role: .destructive) { confirmDelete = true }
                            .fixedSize()
                    }
                    Button("Fertig") {
                        save()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .fixedSize()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
            .frame(width: 540)
            .font(.ui)
            .foregroundStyle(Theme.text)
            .onAppear {
                name = stats.person.name
                meetings = (try? model.database.meetings(of: personId)) ?? []
            }
            .confirmationDialog("\(stats.person.name) löschen?", isPresented: $confirmDelete) {
                Button("Löschen", role: .destructive) {
                    model.delete(stats.person)
                    dismiss()
                }
            } message: {
                Text("Die Stimme wird vergessen. In den Meetings wird die Person wieder zu einer unbekannten Stimme.")
            }
        }
    }

    private func save() {
        guard let stats, name != stats.person.name else { return }
        model.rename(stats.person, to: name)
    }

    /// "12 Meetings · 42 min gesprochen · 230 Stimmproben", for the Mac's sheet and the person's screen on iPhone and iPad.
    static func summary(_ stats: PersonStats) -> String {
        var parts: [String] = []
        parts.append(String(localized: "\(stats.meetings) Meetings", comment: "plural: meetings"))
        if stats.talkTime > 0 { parts.append(String(localized: "\(TimeFormat.duration(stats.talkTime)) gesprochen", comment: "how long a person spoke, e.g. 42 min")) }
        parts.append(String(localized: "\(stats.voiceSamples) Stimmproben", comment: "plural: voice samples of a person"))
        if let email = stats.person.email { parts.append(email) }
        return parts.joined(separator: " · ")
    }
}
