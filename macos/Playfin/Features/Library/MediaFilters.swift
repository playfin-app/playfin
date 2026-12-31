import SwiftUI

/// Filters on the videos themselves, on top of the status and the genre.
struct MediaFilters: Hashable, Sendable {
    enum Picture: String, Sendable, CaseIterable, Identifiable {
        case uhd, hdr
        var id: String { rawValue }
        var label: String { self == .uhd ? "4K" : tr("HDR and Dolby Vision") }
    }

    /// First year of the decade (1990).
    var decade: Int?
    /// Rating given by the public, out of 10.
    var minimumRating: Int?
    var picture: Picture?

    var isActive: Bool { self != MediaFilters() }
    /// Number of filters in use.
    var number: Int { [decade != nil, minimumRating != nil, picture != nil].filter { $0 }.count }

    static let ratings = [9, 8, 7, 6]

    /// `hdrIds`: films known to be in HDR (see `AppModel.hdrMovieIds`).
    func accepts(_ movie: Movie, hdrIds: Set<String>) -> Bool {
        if let decade, movie.productionYear.map({ Self.decade(of: Int($0)) }) != decade { return false }
        if let minimumRating, (movie.communityRating ?? 0) < Float(minimumRating) { return false }
        return switch picture {
        case .none: true
        case .uhd: movie.isUHD
        case .hdr: hdrIds.contains(movie.id)
        }
    }

    static func decade(of year: Int) -> Int { year - year % 10 }

    /// What there is to choose from in a library: no menu for what it does not have.
    struct Choices: Equatable, Sendable {
        var decades: [Int] = []
        var hasRatings = false
        var hasFilms = false

        var isEmpty: Bool { decades.count < 2 && !hasRatings && !hasFilms }

        init() {}

        init(items: [Movie]) {
            decades = Set(items.compactMap { $0.productionYear.map { MediaFilters.decade(of: Int($0)) } }).filter { $0 > 1800 }.sorted(by: >)
            hasRatings = items.contains { ($0.communityRating ?? 0) > 0 }
            // The size of the picture is only known for the films.
            hasFilms = items.contains { $0.itemType == "Movie" && $0.width != nil }
        }
    }
}

extension Movie {
    var isUHD: Bool { formatResolutionTier(width: width.map(Int.init), height: height.map(Int.init)) == "4K UHD" }
}

/// "Surprise me": a title at random among those shown.
enum Surprise {
    /// One that was not watched if there is one, and not the one just proposed.
    static func pick(from items: [Movie], except last: String?) -> Movie? {
        let candidates = items.count > 1 ? items.filter { $0.id != last } : items
        let unwatched = candidates.filter { !$0.isWatched && !$0.isInProgress }
        return (unwatched.isEmpty ? candidates : unwatched).randomElement()
    }
}

extension AppModel {
    /// Films in HDR of a library (nil: of all of them), asked for once per session: the server has to describe each file.
    /// Nil if it did not answer.
    func hdrMovieIds(in libraryId: String?) async -> Set<String>? {
        let key = libraryId ?? ""
        if let known = hdrIdsCache[key] { return known }
        guard let client, !isServerUnreachable else { return nil }
        do {
            let ids = Set(try await client.hdrMovieIds(parentId: libraryId))
            guard self.client === client else { return nil }
            hdrIdsCache[key] = ids
            return ids
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return nil
        }
    }
}

extension AppModel {
    /// HDR films needed by these filters (none when they do not ask for them). The server did not answer: the filter is
    /// removed with a message, rather than an empty grid that would be wrong.
    func hdrIds(for filters: Binding<MediaFilters>, in libraryId: String?) async -> Set<String>? {
        guard filters.wrappedValue.picture == .hdr else { return [] }
        let client = client
        if let ids = await hdrMovieIds(in: libraryId) { return ids }
        // Another profile was opened, or the session has expired: the choice is not to be forgotten for that.
        guard !Task.isCancelled, let client, self.client === client else { return nil }
        filters.wrappedValue.picture = nil
        offlineAlertMessage = isServerUnreachable
            ? tr("Finding the HDR films requires a connection to the Jellyfin server.") : tr("The server could not tell which films are in HDR.")
        return nil
    }
}

/// Menu of these filters: decade, rating, picture.
struct MediaFilterMenu: View {
    @Binding var filters: MediaFilters
    let choices: MediaFilters.Choices

    var body: some View {
        Menu {
            if choices.decades.count > 1 {
                Picker("Years", selection: $filters.decade) {
                    Text("Any year").tag(Int?.none)
                    ForEach(choices.decades, id: \.self) { Text(Self.name(ofDecade: $0)).tag(Int?.some($0)) }
                }
            }
            if choices.hasRatings {
                Picker("Rating", selection: $filters.minimumRating) {
                    Text("Any rating").tag(Int?.none)
                    ForEach(MediaFilters.ratings, id: \.self) { Text("★ \($0) and more").tag(Int?.some($0)) }
                }
            }
            if choices.hasFilms {
                Picker("Picture", selection: $filters.picture) {
                    Text("Any picture").tag(MediaFilters.Picture?.none)
                    ForEach(MediaFilters.Picture.allCases) { Text($0.label).tag(MediaFilters.Picture?.some($0)) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .medium))
                if filters.isActive { Text("\(filters.number)").font(.system(size: 12, weight: .semibold)).monospacedDigit() }
            }
            .foregroundStyle(filters.isActive ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
            .frame(minWidth: 30, minHeight: 30)
            .padding(.horizontal, filters.isActive ? 8 : 0)
            .background(CinemaGlassCapsule(borderOpacity: filters.isActive ? 0.4 : 0.2, shadowRadius: 0))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More filters: years, rating, 4K and HDR")
        .accessibilityLabel("More filters")
    }

    static func name(ofDecade decade: Int) -> String { tr("\(String(decade))s") }
}
