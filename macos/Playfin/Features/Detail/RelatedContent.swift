import AppKit
import SwiftUI

/// What a movie or series page shows besides the item: trailer, bonuses, similar titles. Empty until loaded, and most
/// items have only a part of it: each piece shows when it exists.
struct RelatedContent: Equatable {
    var trailer: Trailer?
    var extras: [ItemExtra] = []
    var similar: [Movie] = []

    enum Trailer: Equatable {
        /// Kept on the server: plays in the app.
        case item(Movie)
        /// On a website (often YouTube): opens in the browser.
        case link(URL)
    }

    init() {}

    init(extras: ItemExtras?, similar: [Movie]) {
        self.similar = similar
        guard let extras else { return }
        trailer = extras.trailers.first.map { .item($0.item) }
            ?? extras.trailerLinks.lazy.compactMap { URL(string: $0.url) }.first.map { .link($0) }
        // The button plays the first trailer; the row only shows the trailers when there are others.
        self.extras = (extras.trailers.count > 1 ? extras.trailers : []) + extras.features
    }
}

/// Name of the kind of a bonus ("Deleted scene"), nil for an unknown one.
enum ExtraKind {
    static func label(_ kind: String?) -> String? {
        switch kind {
        case "Trailer": tr("Trailer")
        case "DeletedScene": tr("Deleted scene")
        case "BehindTheScenes": tr("Behind the scenes")
        case "Interview": tr("Interview")
        case "Featurette": tr("Featurette")
        case "Short": tr("Short film")
        case "Scene": tr("Scene")
        case "Clip": tr("Clip")
        default: nil
        }
    }
}

extension AppModel {
    /// Trailer, bonuses and similar titles of an item (one request per item and per session). Never an error: the page
    /// is complete without them.
    func relatedContent(for item: Movie) async -> RelatedContent {
        if let cached = relatedCache[item.id] { return cached }
        guard let client, !isServerUnreachable else { return RelatedContent() }
        // An episode looks like the other episodes of its own series: nothing useful to suggest.
        let wantsSimilar = item.isSeries || item.isMovie
        async let extras = client.itemExtras(itemId: item.id)
        async let similar = wantsSimilar ? client.similarItems(itemId: item.id, limit: 20) : []
        do {
            let loadedExtras = try await extras
            // Without the similar titles, the page still shows the rest; it asks again at its next opening.
            var loadedSimilar: [Movie]?
            do { loadedSimilar = try await similar } catch where !isSessionExpired(error) {}
            guard self.client === client else { return RelatedContent() }
            remember(loadedSimilar ?? [])
            let content = RelatedContent(extras: loadedExtras, similar: loadedSimilar ?? [])
            if loadedSimilar != nil, loadedExtras.isComplete { relatedCache[item.id] = content }
            return content
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return RelatedContent()
        }
    }
}

/// "Trailer" button of the detail pages, next to "Play". Greyed out until the trailer is known, and when there is none:
/// the buttons after it do not move.
struct TrailerButton: View {
    @Environment(AppModel.self) private var model
    let trailer: RelatedContent.Trailer?

    private var help: String {
        switch trailer {
        case .item: tr("Watch the trailer")
        case .link(let url): tr("Watch the trailer in your browser (\(url.host ?? "web"))")
        case nil: tr("No trailer for this title")
        }
    }

    var body: some View {
        DetailCircleButton(systemName: "movieclapper", tint: .white, caption: tr("Trailer"), help: help) {
            switch trailer {
            case .item(let movie): model.play(movie, fromStart: true)
            case .link(let url): NSWorkspace.shared.open(url)
            case nil: break
            }
        }
        .disabled(trailer == nil)
    }
}

/// Bonuses then similar titles, at the bottom of a movie or series page.
struct RelatedSections: View {
    let content: RelatedContent

    var body: some View {
        // Nothing at all rather than an empty stack: it would leave a gap in the page.
        if !content.extras.isEmpty || !content.similar.isEmpty { rows }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !content.extras.isEmpty {
                Shelf(title: tr("Extras"), titleColor: Theme.Colors.textPrimary, isLazy: true) {
                    ForEach(content.extras, id: \.item.id) { ExtraCard(extra: $0) }
                }
            }
            if !content.similar.isEmpty {
                Shelf(title: tr("More like this"), titleColor: Theme.Colors.textPrimary, cardWidth: Theme.Layout.posterWidth) {
                    ForEach(content.similar, id: \.id) { movie in
                        RouteLink(value: Route.movie(movie.id), isSuggestion: true) {
                            ShelfCard(base: Theme.Layout.posterWidth) {
                                PosterCard(movie: movie, imageHeight: 600, aspectRatio: 2.0 / 3.0).frame(width: $0)
                            }
                        }
                        .buttonStyle(CardButtonStyle())
                    }
                }
            }
        }
        // The page's margin is given back to the rows: they scroll from edge to edge, like the cast.
        .padding(.horizontal, -Theme.Spacing.screenMargin)
        .padding(.top, 10)
    }
}

/// A bonus: a click plays it (it has no page of its own).
struct ExtraCard: View {
    @Environment(AppModel.self) private var model
    let extra: ItemExtra
    @State private var isHovered = false

    static let size = CGSize(width: 260, height: 146)

    private var details: String {
        [ExtraKind.label(extra.kind), extra.item.formattedDuration].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button { model.play(extra.item, fromStart: true) } label: {
            VStack(alignment: .leading, spacing: 8) {
                AsyncArtwork(
                    url: model.episodeThumbnailURL(extra.item, height: 360),
                    blurHash: extra.item.primaryBlurHash,
                    targetBlurHashSize: CGSize(width: 48, height: 27),
                    contentMode: .fill
                ) {
                    Theme.Colors.surface.overlay(
                        Image(systemName: "movieclapper").font(.system(size: 26)).foregroundStyle(Theme.Colors.textTertiary)
                    )
                }
                .frame(width: Self.size.width, height: Self.size.height)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(
                            isHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline,
                            lineWidth: isHovered ? 1.5 : 0.6
                        )
                )
                .overlay(alignment: .bottomTrailing) {
                    if isHovered {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(.white))
                            .padding(10)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .scaleEffect(isHovered ? 1.025 : 1)
                .animation(Theme.Motion.hover, value: isHovered)

                VStack(alignment: .leading, spacing: 2) {
                    Text(extra.item.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    // Always there, even empty: every card of the row keeps the same height.
                    Text(details.isEmpty ? " " : details)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: Self.size.width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .onHover { isHovered = $0 }
        .help("Play \(extra.item.name)")
        .accessibilityLabel([extra.item.name, details].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}
