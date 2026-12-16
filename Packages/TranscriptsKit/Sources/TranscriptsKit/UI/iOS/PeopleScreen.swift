#if os(iOS)
import SwiftUI

/// Everyone the app knows by voice and the voices that wait for a name, as on the Mac.
struct PeopleScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.wideLayout) private var wide
    @State private var allVoices = false

    /// A few of the voices that wait, so the people below stay in reach.
    private static let voicesShown = 3

    var body: some View {
        Group {
            if model.peopleStats.isEmpty && model.reviews.isEmpty {
                MobileEmptyState(
                    systemImage: "person.2",
                    title: String(localized: "Noch niemand bekannt"),
                    message: String(localized: "Nach dem ersten Meeting erscheinen hier die Stimmen. Benenne sie einmal, dann erkennt die App sie in künftigen Meetings wieder.")
                )
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .navigationTitle(AppModel.Section.people.title)
        .toolbar {
            SettingsToolbarItem()
        }
    }

    private var list: some View {
        List {
            if VoicesOverview.isWorthShowing(model) {
                VoicesOverview()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Theme.panel)
                    .listRowSeparator(.hidden)
            }
            if !model.reviews.isEmpty {
                Section {
                    let shown = allVoices ? model.reviews : Array(model.reviews.prefix(Self.voicesShown))
                    ForEach(shown) { review in
                        ReviewRow(review: review)
                            .modifier(PlainListRow())
                    }
                    if shown.count < model.reviews.count {
                        Button {
                            withAnimation(Theme.spring) { allVoices = true }
                        } label: {
                            Text(String(localized: "\(model.reviews.count - shown.count) weitere zeigen", comment: "plural: people, show the other voices without a name"))
                                .font(.small)
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 20)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Theme.panel)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("people.moreVoices")
                    }
                } header: {
                    MobileSectionHeader(title: String(localized: "Ohne Namen", comment: "people: heading over the voices nobody has named yet"), count: model.reviews.count) {
                        Button("Alle durchgehen") { model.startNaming() }
                            .font(.smallMedium)
                            .foregroundStyle(Theme.accent)
                            .accessibilityIdentifier("people.nameAll")
                    }
                }
            }
            Section {
                ForEach(model.peopleStats) { stats in
                    let selected = wide && navigation.personInSplit == stats.person.id
                    Button {
                        navigation.open(person: stats.person.id)
                    } label: {
                        PersonRow(stats: stats)
                            .padding(.horizontal, 20)
                    }
                    .buttonStyle(RowButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(selected ? Theme.selected : Theme.panel)
                    .listRowSeparator(.hidden)
                }
            } header: {
                MobileSectionHeader(title: String(localized: "Bekannt"), count: model.peopleStats.count)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .animation(Theme.spring, value: model.reviews)
    }
}

// MARK: - A person

/// One person: their name, voice and meetings; merge, forget the voice or delete in the menu.
struct PersonScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    let personId: String
    @State private var name = ""
    @State private var meetings: [Meeting] = []
    @State private var confirmDelete = false
    @FocusState private var nameFocused: Bool

    private var stats: PersonStats? { model.peopleStats.first { $0.person.id == personId } }

    var body: some View {
        Group {
            if let stats {
                content(stats)
            } else {
                MobileEmptyState(systemImage: "person.crop.circle.badge.xmark", title: String(localized: "Person gelöscht"), message: String(localized: "Diese Person gibt es nicht mehr."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .navigationTitle(stats?.person.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let stats {
                ToolbarItem(placement: .topBarTrailing) { menu(stats) }
            }
        }
        .onAppear {
            name = stats?.person.name ?? ""
            meetings = (try? model.database.meetings(of: personId)) ?? []
        }
        .onDisappear(perform: save)
        .confirmationDialog("\(stats?.person.name ?? "") löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                if let person = stats?.person {
                    navigation.forget(person: person.id)
                    model.delete(person)
                }
            }
        } message: {
            Text("Die Stimme wird vergessen. In den Meetings wird die Person wieder zu einer unbekannten Stimme.")
        }
    }

    private func content(_ stats: PersonStats) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Avatar(kind: stats.person.isMe ? .me(name: stats.person.name) : .person(name: stats.person.name), size: 44)
                    TextField("Name", text: $name)
                        .font(.title2.weight(.semibold))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("person.name")
                }
                Text(PersonSheet.summary(stats))
                    .font(.small)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 10)

                VoiceProfileSection(person: stats.person)
                    .padding(.top, 24)

                Text("Meetings").font(.smallSemibold).foregroundStyle(Theme.textSecondary).padding(.top, 24)
                VStack(spacing: 0) {
                    ForEach(meetings) { meeting in
                        if let row = model.row(for: meeting.id) {
                            Button {
                                save()
                                navigation.open(meeting: meeting.id)
                            } label: {
                                HomeRow(row: row, time: "\(TimeFormat.compactDay(row.meeting.startedAt)), \(TimeFormat.time(row.meeting.startedAt))", model: model)
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                    if meetings.isEmpty {
                        Text("Noch keinem Meeting zugeordnet.").font(.small).foregroundStyle(Theme.textTertiary).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func menu(_ stats: PersonStats) -> some View {
        Menu {
            if !stats.person.isMe {
                Menu("Zusammenführen …", systemImage: "arrow.triangle.merge") {
                    ForEach(model.people.filter { $0.id != personId && !$0.isMe }) { other in
                        Button(other.name) {
                            navigation.forget(person: personId)
                            model.merge(stats.person, into: other)
                        }
                    }
                }
            }
            Button("Stimme vergessen", systemImage: "waveform.slash") { model.forgetVoice(of: stats.person) }
                .disabled(stats.voiceSamples == 0)
            if !stats.person.isMe {
                Divider()
                Button("Löschen …", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text("Mehr"))
        .accessibilityIdentifier("person.more")
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stats, !trimmed.isEmpty, trimmed != stats.person.name else { return }
        model.rename(stats.person, to: trimmed)
    }
}

/// On a wide iPad: the people with the one picked beside them.
struct PeopleSplit: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            PeopleScreen()
                .environment(model)
                .environment(navigation)
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 440)
        } detail: {
            NavigationStack(path: Binding(get: { navigation.path(for: .people) }, set: { navigation.setPath($0, for: .people) })) {
                Group {
                    if let id = navigation.personInSplit, model.person(id) != nil {
                        PersonScreen(personId: id)
                            .id(id)
                    } else {
                        MobileEmptyState(systemImage: "person.2", title: String(localized: "Niemand ausgewählt"), message: String(localized: "Wähle links eine Person, um ihre Stimme und ihre Meetings zu sehen."))
                            .background(Theme.panel)
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    RouteDestination(route: route)
                }
            }
            .environment(\.openRoute, OpenRouteAction { [navigation] route in navigation.push(route, on: .people) })
            .environment(model)
            .environment(navigation)
        }
        .navigationSplitViewStyle(.balanced)
    }
}
#endif
