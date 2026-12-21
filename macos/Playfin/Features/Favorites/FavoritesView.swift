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
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Theme.Layout.posterWidth, maximum: Theme.Layout.posterWidth), spacing: 20)],
                        alignment: .leading, spacing: 24
                    ) {
                        ForEach(model.favorites, id: \.id) { item in
                            RouteLink(value: Route.movie(item.id)) {
                                PosterCard(movie: item)
                            }
                            .buttonStyle(CardButtonStyle())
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
