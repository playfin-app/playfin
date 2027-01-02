import SwiftUI

/// Presentation of a film or a series that the library does not have: is it the right one, before asking for it? Laid out
/// like the page of a film, without what only a file has (tracks, download, watched…).
struct RequestableTitleView: View {
    @Environment(AppModel.self) private var model
    let id: Int64
    let kind: RequestKind
    let name: String

    @State private var details: RequestableDetails?
    /// The page could not be loaded.
    @State private var loadingProblem: String?
    @State private var isAsking = false
    @State private var problem: String?

    var body: some View {
        Group {
            if let details {
                page(details, title: model.requests.current(details.title))
            } else if let loadingProblem {
                ErrorStateView(title: name, message: loadingProblem, systemImage: "questionmark.folder", retry: { Task { await load() } })
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Signed in again in the settings meanwhile: asked once more.
        .task(id: model.requests.isSignedIn) { await load() }
    }

    private func load() async {
        loadingProblem = nil
        do {
            let found = try await model.requests.details(id: id, kind: kind)
            withAnimation(Theme.Motion.fade) { details = found }
        } catch {
            guard !Task.isCancelled, details == nil else { return }
            loadingProblem = RequestText.message(for: error)
        }
    }

    private func page(_ details: RequestableDetails, title: RequestableTitle) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DetailTopSpace()

                VStack(alignment: .leading, spacing: 6) {
                    Text(title.title)
                        .font(Theme.Typography.detail)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if !details.tagline.isEmpty {
                        Text(details.tagline).font(.title3).italic().foregroundStyle(Theme.Colors.textSecondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: 580, alignment: .leading)

                metadata(details)

                if !title.overview.isEmpty { ExpandableOverview(text: title.overview, lineLimit: 4, maxWidth: 600) }

                HStack(alignment: .bottom, spacing: 24) {
                    buttons(details, title: title)
                    Spacer(minLength: 24)
                    if !details.madeBy.isEmpty {
                        CreditLine(title: kind == .movie ? tr("Directed by") : tr("Created by"), names: details.madeBy.prefix(3).joined(separator: ", "))
                            .frame(maxWidth: 320, alignment: .trailing)
                    }
                }
                .padding(.top, 6)

                if let problem { Text(problem).font(.callout).foregroundStyle(Theme.Colors.warning) }

                AfterPageChange {
                    cast(details.cast).padding(.top, 12)
                    similar(details.similar)
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, 60)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { BackdropPicture(url: details.backdropUrl.flatMap(URL.init(string:)), blurHash: nil) }
    }

    private func metadata(_ details: RequestableDetails) -> some View {
        HStack(spacing: 8) {
            Text(RequestText.summary(of: details).joined(separator: "  ·  "))
            if let rating = details.rating {
                Text("·").foregroundStyle(Theme.Colors.textTertiary)
                HStack(spacing: 3) {
                    Image(systemName: "star.fill").font(.system(size: 11))
                    Text(String(format: "%.1f", rating))
                }
            }
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Theme.Colors.textSecondary)
        .lineLimit(1)
    }

    private func buttons(_ details: RequestableDetails, title: RequestableTitle) -> some View {
        HStack(spacing: 14) {
            if case .movie(let libraryId) = title.route {
                PlayButton(title: tr("Open in the library"), systemImage: "rectangle.stack") { model.openPage(.movie(libraryId)) }
            }
            if RequestText.canRequest(title) {
                PlayButton(title: RequestText.ask(for: kind), systemImage: "plus") { request(title) }
                    .disabled(isAsking)
            }
            TrailerButton(trailer: details.trailerUrl.flatMap(URL.init(string:)).map { .link($0) })
            RequestStatusPill(status: title.status)
            if isAsking { ProgressView().controlSize(.small) }
        }
        .fixedSize()
    }

    /// The library may not know them: no page to open.
    @ViewBuilder
    private func cast(_ people: [RequestablePerson]) -> some View {
        if !people.isEmpty {
            Shelf(title: tr("Cast & Crew"), titleColor: Theme.Colors.textPrimary, isLazy: true) {
                ForEach(people, id: \.id) { PersonAvatar(name: $0.name, role: $0.role, url: $0.pictureUrl.flatMap(URL.init(string:))) }
            }
            .padding(.horizontal, -Theme.Spacing.screenMargin)
        }
    }

    @ViewBuilder
    private func similar(_ titles: [RequestableTitle]) -> some View {
        if !titles.isEmpty {
            Shelf(title: tr("More like this"), titleColor: Theme.Colors.textPrimary, cardWidth: Theme.Layout.posterWidth) {
                ForEach(titles, id: \.key) { title in
                    let current = model.requests.current(title)
                    RouteLink(value: current.route, isSuggestion: true) {
                        ShelfCard(base: Theme.Layout.posterWidth) { RequestableCard(title: current).frame(width: $0) }
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
            .padding(.horizontal, -Theme.Spacing.screenMargin)
        }
    }

    private func request(_ title: RequestableTitle) {
        isAsking = true
        problem = nil
        Task {
            do { try await model.requests.request(title) } catch { problem = RequestText.message(for: error) }
            isAsking = false
        }
    }
}

/// Poster of a title known to the request server: what the library already has is marked.
private struct RequestableCard: View {
    let title: RequestableTitle
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { RequestablePoster(title: title) }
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
            Text(title.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(Theme.Motion.hover, value: isHovered)
    }
}
