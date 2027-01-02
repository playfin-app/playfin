import SwiftUI

/// Page of a person (actor, director): everything they appear in across the libraries, sorted into
/// Movies / Series / Other.
struct PersonView: View {
    @Environment(AppModel.self) private var model
    let personId: String
    let name: String

    @State private var items: [Movie] = []
    @State private var isLoading = true
    @State private var error: String?

    private var sections: [(title: String, items: [Movie])] {
        let movies = items.filter { $0.itemType == "Movie" }
        let series = items.filter(\.isSeries)
        let others = items.filter { $0.itemType != "Movie" && !$0.isSeries }
        return [(tr("Movies"), movies), (tr("Series"), series), (tr("Other"), others)].filter { !$0.1.isEmpty }
    }

    private var countText: LocalizedStringKey {
        switch items.count {
        case 0: "Nothing in your libraries"
        case 1: "1 title in your libraries"
        default: "\(items.count) titles in your libraries"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 20) {
                    AsyncArtwork(url: model.personImageURL(personId, height: 400), contentMode: .fill) {
                        Circle().fill(Theme.Colors.surface)
                            .overlay(Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(.secondary))
                    }
                    .frame(width: 120, height: 120)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name).font(Theme.Typography.detail).lineLimit(2)
                        if !isLoading {
                            Text(countText).foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
                .padding(.top, 64)

                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if let error {
                    ErrorStateView(title: tr("Search failed"), message: error, retry: { Task { await load() } })
                        .frame(height: 260)
                } else {
                    ForEach(sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(section.title).font(Theme.Typography.section)
                            PosterGrid(items: section.items)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, 40)
            .musicMiniBarBottomClearance()
        }
        .background(Theme.Colors.background)
        .task { await load() }
        .onChange(of: model.deletedIds) { _, ids in items.removeAll { ids.contains($0.id) } }
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            items = try await model.itemsWithPerson(personId)
        } catch {
            self.error = model.message(for: error)
        }
        isLoading = false
    }
}
