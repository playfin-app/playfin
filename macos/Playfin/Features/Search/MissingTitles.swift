import SwiftUI

/// Films and series that the library does not have, found by the request server, under the results of a search.
struct MissingTitles: View {
    @Environment(AppModel.self) private var model
    let query: String
    /// Nothing was found in the library: this is then all there is.
    let isAlone: Bool

    @State private var titles: [RequestableTitle] = []
    @State private var isSearching = true
    @State private var problem: String?

    /// Searched again after a new sign-in, too.
    private struct Asked: Equatable {
        let query: String
        let server: String?
        let isSignedIn: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Not in your library").font(.title2.bold())
                if isSearching { ProgressView().controlSize(.small) }
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Theme.Colors.warning)
            } else if titles.isEmpty, !isSearching {
                Text(isAlone ? "Nothing was found, in your library or outside it." : "Nothing else was found.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.requests.givesPosters, titles.contains(where: { $0.posterUrl != nil }) {
                Text("To see the posters, turn on \"Enable Image Caching\" in the general settings of your request server.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 14)], alignment: .leading, spacing: 14) {
                ForEach(titles, id: \.key) { title in
                    MissingTitleRow(title: title) { status in
                        if let index = titles.firstIndex(where: { $0.key == title.key }) { titles[index].status = status }
                    }
                }
            }
        }
        .task(id: Asked(query: query, server: model.requests.address, isSignedIn: model.requests.isSignedIn)) {
            isSearching = true
            // Longer than for the library: this server asks another one.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                let found = try await model.requests.missingTitles(query)
                guard !Task.isCancelled else { return }
                titles = found
                problem = nil
            } catch {
                guard !Task.isCancelled else { return }
                titles = []
                problem = RequestText.message(for: error)
            }
            isSearching = false
        }
    }
}

private extension RequestableTitle {
    /// A film and a series can have the same number.
    var key: String { "\(kind)-\(id)" }
}

private struct MissingTitleRow: View {
    @Environment(AppModel.self) private var model
    let title: RequestableTitle
    let onRequested: (RequestStatus) -> Void
    @State private var isAsking = false
    @State private var problem: String?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncArtwork(url: title.posterUrl.flatMap(URL.init(string:)), blurHash: nil, contentMode: .fill) {
                Theme.Colors.surfaceHover.overlay(
                    Image(systemName: title.kind == .movie ? "film" : "tv").foregroundStyle(Theme.Colors.textTertiary)
                )
            }
            .frame(width: 60, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(title.title).font(.headline).lineLimit(1)
                Text([title.kind == .movie ? tr("Film") : tr("Series (one)"), title.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(Theme.Colors.warning).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(title.overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 10) {
                    if let status = RequestText.status(title.status) {
                        Text(status)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Theme.Colors.surfaceHover))
                    }
                    if RequestText.canRequest(title) {
                        Button(title.kind == .movie ? "Request" : "Request every season", action: request)
                            .controlSize(.small)
                            .disabled(isAsking)
                        if isAsking { ProgressView().controlSize(.small) }
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.Colors.surface))
    }

    private func request() {
        isAsking = true
        problem = nil
        Task {
            defer { isAsking = false }
            do {
                onRequested(try await model.requests.request(title))
            } catch {
                problem = RequestText.message(for: error)
            }
        }
    }
}
