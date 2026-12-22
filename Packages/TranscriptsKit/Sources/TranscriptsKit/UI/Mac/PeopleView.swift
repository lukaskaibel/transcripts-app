#if os(macOS)
import SwiftUI

/// Everyone the app knows by voice, and before them the voices that wait for a name.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    /// The person hovered in the list, whose voice stands out on the map.
    @State private var highlighted: String?

    var body: some View {
        Group {
            if model.peopleStats.isEmpty && model.reviews.isEmpty {
                EmptyState(systemImage: "person.2", title: String(localized: "Noch niemand bekannt"), message: String(localized: "Nach dem ersten Meeting erscheinen hier die Stimmen. Benenne sie einmal, dann erkennt die App sie in künftigen Meetings wieder."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if VoicesOverview.isWorthShowing(model) {
                            VoicesOverview(highlighted: highlighted)
                                .padding(.bottom, 22)
                        }
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if !model.reviews.isEmpty {
                                UnnamedVoicesCard().padding(.bottom, 18)
                            }
                            ForEach(model.peopleStats) { stats in
                                PageRow { model.open(person: stats.person.id) } label: {
                                    PersonRow(stats: stats)
                                }
                                .onHover { inside in
                                    if inside { highlighted = stats.person.id } else if highlighted == stats.person.id { highlighted = nil }
                                }
                                .debugFrame("person.row.\(stats.person.id)")
                            }
                        }
                    }
                    .frame(maxWidth: 640)
                    .padding(.horizontal, compact ? 22 : 40)
                    .padding(.top, compact ? 4 : 18)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// A person's page in the Mac's window, with its buttons in the toolbar.
struct PersonDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let stats: PersonStats
    /// A meeting opened from here lies over it.
    var isCovered: Bool
    @State private var showsVoice = false
    @State private var deleting = false

    var body: some View {
        ScrollView {
            PersonPage(stats: stats, showsVoice: $showsVoice) { model.select($0) }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, compact ? 22 : 40)
                .padding(.top, compact ? 4 : 18)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity)
        }
        .toolbar {
            if !isCovered, !model.showsLive {
                BackToolbarItem(model: model)
                ToolbarSpacer(.flexible)
                ToolbarItem {
                    Menu {
                        PersonMenuItems(stats: stats, showsVoice: $showsVoice) { model.open(person: $0.id) } onDelete: { deleting = true }
                    } label: {
                        Label("Mehr", systemImage: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .help("Mehr")
                }
            }
        }
        .onKeyPress(.escape) {
            guard model.overlay == nil, !isCovered else { return .ignored }
            model.goBack()
            return .handled
        }
        .onChange(of: model.showsLive) { _, shown in if shown { showsVoice = false } }
        .confirmationDialog("\(stats.person.name) löschen?", isPresented: $deleting) {
            Button("Löschen", role: .destructive) {
                let person = stats.person
                model.goBack()
                model.delete(person)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Stimme wird vergessen. In den Meetings wird die Person wieder zu einer unbekannten Stimme.")
        }
    }
}
#endif
