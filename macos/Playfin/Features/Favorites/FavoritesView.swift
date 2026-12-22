import SwiftUI

/// "Favourites" view in Cinema Pure style: every movie, series and episode marked with a heart.
struct FavoritesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Favourites")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                if !model.favorites.isEmpty {
                    Text("\(model.favorites.count)")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .monospacedDigit()
                }
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, Theme.Spacing.floatingNavTopInset)
            .padding(.bottom, 16)

            if model.favorites.isEmpty {
                ContentUnavailableView {
                    Label("No favourites yet", systemImage: "heart")
                } description: {
                    Text("Use the heart on a movie or series page to find it here.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // By type, as in the search: posters and square covers each keep their shape.
                    let sections = SearchGrouping.sections(from: model.favorites)
                    VStack(alignment: .leading, spacing: 28) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 14) {
                                if sections.count > 1 { Text(section.title).font(Theme.Typography.section) }
                                PosterGrid(items: section.items)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.vertical, Theme.Spacing.md)
                    .musicMiniBarBottomClearance()
                }
            }
        }
        .background(Theme.Colors.background)
        .task {
            if let client = model.client { await model.loadFavorites(client) }
        }
    }
}
