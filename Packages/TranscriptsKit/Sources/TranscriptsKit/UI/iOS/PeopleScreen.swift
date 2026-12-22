#if os(iOS)
import SwiftUI

/// Everyone the app knows by voice and the voices that wait for a name, as on the Mac.
struct PeopleScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    @Environment(\.wideLayout) private var wide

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
                UnnamedVoicesCard()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Theme.panel)
                    .listRowSeparator(.hidden)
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

/// One person's page; merge, forget the voice or delete in the menu.
struct PersonScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(MobileNavigation.self) private var navigation
    let personId: String
    @State private var showsVoice = false
    @State private var confirmDelete = false

    private var stats: PersonStats? { model.peopleStats.first { $0.person.id == personId } }

    var body: some View {
        Group {
            if let stats {
                ScrollView {
                    PersonPage(stats: stats, showsVoice: $showsVoice) { navigation.open(meeting: $0) }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            } else {
                MobileEmptyState(systemImage: "person.crop.circle.badge.xmark", title: String(localized: "Person gelöscht"), message: String(localized: "Diese Person gibt es nicht mehr."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let stats {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        PersonMenuItems(stats: stats, showsVoice: $showsVoice) { other in
                            navigation.forget(person: personId)
                            navigation.open(person: other.id)
                        } onDelete: { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel(Text("Mehr"))
                    .accessibilityIdentifier("person.more")
                }
            }
        }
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
