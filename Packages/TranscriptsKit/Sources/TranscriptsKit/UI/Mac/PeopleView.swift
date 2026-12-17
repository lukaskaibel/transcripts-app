#if os(macOS)
import SwiftUI

/// Everyone the app knows by voice, and before them the voices that wait for a name.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    @State private var selected: PersonStats?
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
                                HStack {
                                    HomeHeading(title: String(localized: "Ohne Namen", comment: "people: heading over the voices nobody has named yet"))
                                    Button("Alle durchgehen") { model.startNaming() }
                                        .buttonStyle(PrimaryButtonStyle())
                                        .fixedSize()
                                        .help("Eine Stimme nach der anderen anhören und benennen")
                                }
                                .padding(.bottom, 4)
                                ForEach(model.reviews) { review in
                                    ReviewRow(review: review)
                                }
                                HomeHeading(title: String(localized: "Bekannt")).padding(.top, 30).padding(.bottom, 4)
                            }
                            ForEach(model.peopleStats) { stats in
                                PageRow { selected = stats } label: {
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
        .sheet(item: $selected) { stats in
            PersonSheet(personId: stats.person.id)
                .id(stats.person.id)
        }
        .onChange(of: model.openPersonId, initial: true) { _, personId in
            guard let personId, let stats = model.peopleStats.first(where: { $0.person.id == personId }) else { return }
            selected = stats
            model.openPersonId = nil
        }
    }
}
#endif
