import SwiftUI

/// The downloaded episodes of a series, in their order.
struct DownloadedSeries: Identifiable, Equatable {
    /// Identifier of the series, or its name if the server gave none.
    let id: String
    let name: String
    let episodes: [Movie]

    // In small steps, with their types: Xcode 26 gives up on a single expression.
    static func all(in items: [Movie]) -> [DownloadedSeries] {
        let episodes = items.filter { $0.itemType == "Episode" }
        let groups: [String: [Movie]] = Dictionary(grouping: episodes, by: identifier)
        let series: [DownloadedSeries] = groups.map { id, list in
            let name: String = list.compactMap(\.seriesName).first ?? tr("Series (one)")
            return DownloadedSeries(id: id, name: name, episodes: list.sorted(by: isBefore))
        }
        return series.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func identifier(ofSeriesOf episode: Movie) -> String {
        if let id = episode.seriesId, !id.isEmpty { return id }
        return episode.seriesName ?? ""
    }

    private static func isBefore(_ one: Movie, _ other: Movie) -> Bool {
        let (season, otherSeason) = (one.parentIndexNumber ?? 0, other.parentIndexNumber ?? 0)
        if season != otherSeason { return season < otherSeason }
        let (number, otherNumber) = (one.indexNumber ?? 0, other.indexNumber ?? 0)
        return number == otherNumber ? one.name < other.name : number < otherNumber
    }

    /// By season. Without a number: the special episodes, at the end.
    var seasons: [(number: Int, title: String, episodes: [Movie])] {
        let bySeason = Dictionary(grouping: episodes) { $0.parentIndexNumber ?? 0 }
        return bySeason.keys.sorted { ($0 == 0 ? .max : $0) < ($1 == 0 ? .max : $1) }.map { number in
            let list = bySeason[number] ?? []
            return (Int(number), number == 0 ? list.compactMap(\.seasonName).first ?? tr("Specials") : tr("Season \(Int(number))"), list)
        }
    }

    static func count(_ number: Int) -> String { number == 1 ? tr("1 episode") : tr("\(number) episodes") }

    /// "5 · Buggy the Clown".
    static func title(of episode: Movie) -> String {
        episode.indexNumber.map { "\($0) · \(episode.name)" } ?? episode.name
    }
}

/// Card of a series on the Downloads screen.
struct DownloadedSeriesCard: View {
    @Environment(AppModel.self) private var model
    let series: DownloadedSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    if let first = series.episodes.first {
                        AsyncArtwork(url: model.imageURL(first, .primary, height: 600), blurHash: model.blurHash(for: first), contentMode: .fill) {
                            Theme.Colors.surface.overlay(Image(systemName: "tv").font(.system(size: 32)).foregroundStyle(Theme.Colors.textTertiary))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Colors.hairline, lineWidth: 0.6))
            VStack(alignment: .leading, spacing: 2) {
                Text(series.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.Colors.textPrimary).lineLimit(1)
                Text(DownloadedSeries.count(series.episodes.count)).font(.system(size: 12)).foregroundStyle(Theme.Colors.textSecondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Page of a series on the Downloads screen: only the episodes that are on this Mac.
struct DownloadedSeriesView: View {
    @Environment(AppModel.self) private var model
    let id: String
    let name: String

    private var series: DownloadedSeries? { DownloadedSeries.all(in: model.downloads.downloadedItems()).first { $0.id == id } }

    var body: some View {
        // Read again when the downloads change: another episode has just arrived, or one was deleted.
        let ids = model.downloads.downloadedIds
        let series = ids.isEmpty ? nil : series
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header(series)
                if let series { DownloadedSeasons(series: series) }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, 40)
            .musicMiniBarBottomClearance()
        }
        .background(Theme.Colors.background)
        // The last one was deleted: nothing left to show.
        .onChange(of: series == nil, initial: true) { _, isGone in if isGone { model.closePage(.downloadedSeries(id: id, name: name)) } }
    }

    private func header(_ series: DownloadedSeries?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).font(Theme.Typography.detail).lineLimit(2)
            if let series {
                Text(DownloadedSeries.count(series.episodes.count)).font(.system(size: 15)).foregroundStyle(Theme.Colors.textTertiary)
            }
            Spacer()
            if !id.isEmpty, series?.episodes.first?.seriesId == id, !model.isServerUnreachable {
                RouteLink(tr("All the episodes"), value: Route.movie(id))
            }
        }
        .padding(.top, 64)
    }
}

struct DownloadedSeasons: View {
    let series: DownloadedSeries

    var body: some View {
        ForEach(series.seasons, id: \.number) { season in
            VStack(alignment: .leading, spacing: 10) {
                Text(season.title).font(Theme.Typography.section)
                LazyVStack(spacing: 0) {
                    ForEach(season.episodes, id: \.id) { episode in
                        DownloadedEpisodeRow(episode: episode)
                        if episode.id != season.episodes.last?.id { Divider().overlay(Theme.Colors.hairline).padding(.leading, 158) }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .fill(Theme.Colors.surface)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
                )
            }
        }
    }
}

/// An episode on this Mac: a click opens its page, and the button on its picture plays it.
private struct DownloadedEpisodeRow: View {
    @Environment(AppModel.self) private var model
    let episode: Movie
    @State private var isHovered = false

    private var current: Movie { model.changedItems[episode.id] ?? episode }

    private var detail: String {
        let size = model.downloads.completedSizes[episode.id].map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        return [current.formattedDuration, size, current.isWatched ? tr("Watched") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 14) {
            AsyncArtwork(url: model.episodeThumbnailURL(episode, height: 200), blurHash: episode.primaryBlurHash, contentMode: .fill) {
                Theme.Colors.surfaceHover.overlay(Image(systemName: "tv").foregroundStyle(Theme.Colors.textTertiary))
            }
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { if isHovered { PlayOverlayButton(item: current, size: 30) } }
            .overlay(alignment: .bottom) {
                if let fraction = current.playbackFraction { ProgressBar(fraction: fraction).padding(6) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(DownloadedSeries.title(of: episode)).font(.headline).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button { model.downloads.remove(episode.id) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.Colors.surface))
            }
            .buttonStyle(.plain)
            .help("Delete download")
            .accessibilityLabel("Delete download")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { model.openPage(.movie(episode.id)) }
        .accessibilityAction { model.openPage(.movie(episode.id)) }
        .contextMenu {
            Button(current.resumeSeconds > 0 ? "Resume playback" : "Play", systemImage: "play.fill") { model.play(current) }
            WatchedMenuItems(movie: current)
            Divider()
            RouteLink(tr("Details"), value: Route.movie(episode.id))
        }
    }
}

/// Automatic download of the next episodes, where the downloads are: in the settings alone, nobody found it.
struct NextEpisodesMenu: View {
    @Bindable var settings: SettingsModel

    var body: some View {
        let count = settings.values.downloadNextEpisodes
        let title = switch count {
        case 0: tr("Automatic download: off")
        case 1: tr("Automatic download: next episode")
        default: tr("Automatic download: next \(Int(count)) episodes")
        }
        VStack(alignment: .trailing, spacing: 4) {
            Menu {
                Picker("Download the next episodes automatically", selection: $settings.values.downloadNextEpisodes) { NextEpisodesChoices() }
                    .pickerStyle(.inline)
            } label: {
                Label(title, systemImage: "arrow.down.circle")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6.5)
                    .background(Capsule().fill(count == 0 ? Theme.Colors.surface : Theme.Colors.surfaceSelected))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            Text(count == 0 ? "Downloads the next episodes while you watch a series." : "Starts after two minutes of an episode, downloaded or not.")
                .font(.caption).foregroundStyle(Theme.Colors.textTertiary)
        }
    }
}

struct NextEpisodesChoices: View {
    var body: some View {
        Text("Never").tag(UInt32(0))
        Text("The next one").tag(UInt32(1))
        ForEach([2, 3, 5, 10] as [UInt32], id: \.self) { Text("The next \($0)").tag($0) }
    }
}
