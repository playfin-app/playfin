import SwiftUI

/// Films and series that the library does not have, found by the request server: each kind apart, the one of the best result
/// first.
struct MissingTitles: View {
    let titles: [RequestableTitle]
    let results: SearchResults
    /// The last request that was refused.
    @State private var problem: String?

    private var kinds: [RequestKind] {
        titles.first?.kind == .tv ? [.tv, .movie] : [.movie, .tv]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let problem = results.outsideProblem ?? problem {
                Text(problem).font(.callout).foregroundStyle(Theme.Colors.warning)
            }
            if titles.isEmpty, results.outsideProblem == nil {
                Group {
                    if results.isSearchingOutside {
                        ProgressView()
                    } else {
                        Text(results.hasNothing ? "Nothing was found, in your library or outside it." : "Nothing else was found.")
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            }
            ForEach(kinds, id: \.self) { kind in
                let titles = titles.filter { $0.kind == kind }
                if !titles.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        SearchHeader(title: kind == .movie ? tr("Movies") : tr("Series"), count: String(titles.count))
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: SearchView.columns.min, maximum: SearchView.columns.max),
                                               spacing: PosterGridLayout.columnSpacing, alignment: .top)],
                            alignment: .leading, spacing: PosterGridLayout.rowSpacing
                        ) {
                            ForEach(titles, id: \.key) { MissingTitleCard(title: $0, problem: $problem) }
                        }
                    }
                }
            }
        }
    }
}

/// A poster like those of the library, with what it takes to ask for the title.
private struct MissingTitleCard: View {
    @Environment(AppModel.self) private var model
    let title: RequestableTitle
    @Binding var problem: String?
    @State private var isHovered = false
    @State private var isAsking = false

    private var details: String {
        [title.year.map(String.init), RequestText.status(title.status)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RouteLink(value: title.route) { RequestableArtwork(title: title, isHovered: isHovered) }
                .buttonStyle(CardButtonStyle())
                // The same page as the name under it.
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                RouteLink(value: title.route) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(details)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(title.title)
                if RequestText.canRequest(title) { requestButton }
            }
            // The same for every card: a lazy grid whose cards differ never stops measuring them.
            .frame(height: 50, alignment: .top)
        }
        .onHover { isHovered = $0 }
    }

    private var requestButton: some View {
        Button(action: request) {
            Group {
                if isAsking {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                }
            }
            .frame(width: 28, height: 28)
            .background(Circle().fill(Theme.Colors.surfaceHover))
            .overlay(Circle().strokeBorder(Theme.Colors.glassBorder, lineWidth: 0.7))
            .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isAsking)
        .help(RequestText.ask(for: title.kind))
        .accessibilityLabel(Text(verbatim: "\(RequestText.ask(for: title.kind)), \(title.title)"))
    }

    private func request() {
        isAsking = true
        problem = nil
        Task {
            do {
                try await model.requests.request(title)
            } catch {
                problem = "\(title.title) — \(RequestText.message(for: error))"
            }
            isAsking = false
        }
    }
}

/// Picture of a title known to the request server, marked when it opens in the library.
struct RequestableArtwork: View {
    let title: RequestableTitle
    let isHovered: Bool

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                AsyncArtwork(url: title.posterUrl.flatMap(URL.init(string:)), blurHash: nil, contentMode: .fill) {
                    Theme.Colors.surface.overlay(
                        Image(systemName: title.kind == .movie ? "film" : "tv")
                            .font(.system(size: 32)).foregroundStyle(Theme.Colors.textTertiary)
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(isHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline, lineWidth: isHovered ? 1.5 : 0.6)
            )
            .overlay(alignment: .topTrailing) {
                if case .movie = title.route {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.black, .white)
                        .padding(8)
                        .accessibilityLabel("In the library")
                }
            }
            .contentShape(Rectangle())
            .animation(Theme.Motion.hover, value: isHovered)
    }
}

/// "On its way": nothing for a title that nobody has asked for.
struct RequestStatusPill: View {
    let status: RequestStatus

    var body: some View {
        if let text = RequestText.status(status) {
            Text(text)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Theme.Colors.surfaceHover))
        }
    }
}
