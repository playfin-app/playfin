import SwiftUI

/// Downloads screen (always reachable, even without a server): in progress, waiting, failures, then what
/// is available offline, sorted into Movies / Series / Audiobooks. A series is one card, whatever the number of episodes.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    private var downloads: DownloadsModel { model.downloads }
    private var inProgress: [DownloadInfo] { downloads.items.filter { $0.state == .downloading } }
    private var waiting: [DownloadInfo] { DownloadQueue.waiting(in: downloads.items) }
    private var failed: [DownloadInfo] { downloads.items.filter { $0.state == .failed } }
    private var completed: [DownloadInfo] { downloads.items.filter { $0.state == .completed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Downloads")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                if downloads.usedBytes > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(downloads.usedBytes), countStyle: .file))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                Spacer()
                if downloads.canDownload { NextEpisodesMenu(settings: model.settings) }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, Theme.Spacing.floatingNavTopInset)
            .padding(.bottom, 16)

            if downloads.items.isEmpty {
                ErrorStateView(
                    title: tr("No downloads"),
                    message: downloads.canDownload
                        ? tr("Download a movie, an episode or a season from its page to watch it without a connection.")
                        : tr("The server administrator does not allow downloads for this account."),
                    systemImage: "arrow.down.circle"
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if !inProgress.isEmpty { section(tr("In progress"), items: inProgress) }
                        if !waiting.isEmpty { section(tr("Waiting"), items: waiting, reorderable: true) }
                        if !failed.isEmpty { section(tr("Failed"), items: failed) }
                        if !completed.isEmpty { completedSection }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.vertical, Theme.Spacing.md)
                    .musicMiniBarBottomClearance()
                }
            }
        }
        .background(Theme.Colors.background)
        .onAppear { downloads.refresh() }
    }

    private func section(_ title: String, items: [DownloadInfo], reorderable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.Typography.section)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.itemId) { index, info in
                    DownloadRow(info: info, canMoveUp: reorderable && index > 0, canMoveDown: reorderable && index < items.count - 1)
                    if index < items.count - 1 { Divider().overlay(Theme.Colors.hairline).padding(.leading, 64) }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .fill(Theme.Colors.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                            .strokeBorder(Theme.Colors.hairline, lineWidth: 0.8)
                    )
            )
        }
    }

    private var completedSection: some View {
        let downloaded = downloads.downloadedItems()
        let movies = downloaded.filter { !$0.isAudio && $0.itemType != "Episode" }
        let audio = downloaded.filter(\.isAudio)
        let series = DownloadedSeries.all(in: downloaded)
        return VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline) {
                Text("Available offline").font(.title2.bold())
                Text(ByteCountFormatter.string(fromByteCount: Int64(downloads.usedBytes), countStyle: .file))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if !movies.isEmpty { shelf(tr("Movies"), items: movies) }
            if !series.isEmpty {
                Shelf(title: tr("Series"), horizontalPadding: 0, cardWidth: Theme.Layout.posterWidth) {
                    ForEach(series) { entry in
                        RouteLink(value: Route.downloadedSeries(id: entry.id, name: entry.name)) {
                            ShelfCard(base: Theme.Layout.posterWidth) { DownloadedSeriesCard(series: entry).frame(width: $0) }
                        }
                        .buttonStyle(CardButtonStyle())
                        .contextMenu {
                            Button("Delete these downloads", systemImage: "trash", role: .destructive) {
                                entry.episodes.forEach { downloads.remove($0.id) }
                            }
                        }
                    }
                }
            }
            if !audio.isEmpty { shelf(tr("Audiobooks"), items: audio) }
        }
    }

    private func shelf(_ title: String, items: [Movie]) -> some View {
        // One shape for the row: its first card gives it its height.
        let ratio = Movie.commonCardAspectRatio(of: items)
        return Shelf(title: title, horizontalPadding: 0, cardWidth: Theme.Layout.posterWidth) {
            ForEach(items, id: \.id) { item in
                RouteLink(value: Route.movie(item.id)) {
                    ShelfCard(base: Theme.Layout.posterWidth) { PosterCard(movie: item, aspectRatio: ratio).frame(width: $0) }
                }
                .buttonStyle(CardButtonStyle())
                .contextMenu {
                    Button("Play", systemImage: "play.fill") { model.play(item) }
                    WatchedMenuItems(movie: item)
                    Divider()
                    Button("Delete download", systemImage: "trash", role: .destructive) {
                        downloads.remove(item.id)
                    }
                }
            }
        }
    }
}

/// A row of the queue: title, progress, speed, remaining time, connections and actions.
private struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let info: DownloadInfo
    var canMoveUp = false
    var canMoveDown = false

    private var downloads: DownloadsModel { model.downloads }

    var body: some View {
        HStack(spacing: 14) {
            DownloadProgressRing(fraction: info.fraction, state: info.state)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title).font(.headline).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(info.state == .failed ? Theme.Colors.error : .secondary).lineLimit(2)
                if info.state == .downloading || info.state == .paused {
                    ProgressView(value: info.fraction).tint(Theme.Colors.accent)
                }
            }
            Spacer(minLength: 12)
            actions
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(info.totalBytes), countStyle: .file)
        let done = ByteCountFormatter.string(fromByteCount: Int64(info.downloadedBytes), countStyle: .file)
        switch info.state {
        case .downloading:
            var parts = [tr("\(done) of \(size)")]
            if info.bytesPerSecond > 0 {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(info.bytesPerSecond), countStyle: .file) + "/s")
            }
            if let eta = info.etaSeconds { parts.append(tr("\(formatDuration(eta)) left")) }
            parts.append(info.rangesSupported
                ? (info.connections > 1 ? tr("\(info.connections) connections") : tr("1 connection"))
                : tr("1 connection (the server does not allow splitting)"))
            return parts.joined(separator: " · ")
        case .queued: return info.totalBytes > 0 ? tr("Waiting · \(done) of \(size)") : tr("Waiting")
        case .paused: return tr("Paused · \(done) of \(size)")
        case .failed: return info.error ?? tr("Failed")
        case .completed: return size
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            switch info.state {
            case .downloading:
                iconButton("pause.fill", tr("Pause")) { downloads.pause(info.itemId) }
            case .paused:
                iconButton("play.fill", tr("Resume")) { downloads.resume(info.itemId) }
            case .failed:
                iconButton("arrow.clockwise", tr("Try again")) { downloads.retry(info.itemId) }
            case .queued, .completed:
                EmptyView()
            }
            if canMoveUp || canMoveDown {
                iconButton("chevron.up", tr("Move up in the queue")) {
                    moveBy(-1)
                }
                .disabled(!canMoveUp)
                iconButton("chevron.down", tr("Move down in the queue")) {
                    moveBy(1)
                }
                .disabled(!canMoveDown)
            }
            iconButton("xmark", info.state == .completed ? tr("Delete") : tr("Cancel")) { downloads.remove(info.itemId) }
        }
    }

    private func moveBy(_ offset: Int) {
        guard let index = DownloadQueue.index(of: info.itemId, movedBy: offset, in: downloads.items) else { return }
        downloads.move(info.itemId, to: index)
    }

    private func iconButton(_ systemImage: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.Colors.surface))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Progress ring of a download (or its state).
struct DownloadProgressRing: View {
    let fraction: Double
    let state: DownloadState

    var body: some View {
        ZStack {
            Circle().stroke(Theme.Colors.surface, lineWidth: 3)
            Circle()
                .trim(from: 0, to: state == .completed ? 1 : fraction)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Theme.Motion.standard, value: fraction)
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(color)
        }
    }

    private var color: Color {
        switch state {
        case .failed: return Theme.Colors.error
        case .completed: return Theme.Colors.reachable
        case .paused, .queued: return .secondary
        case .downloading: return Theme.Colors.accent
        }
    }

    private var icon: String {
        switch state {
        case .completed: return "checkmark"
        case .failed: return "exclamationmark"
        case .paused: return "pause.fill"
        case .queued: return "clock"
        case .downloading: return "arrow.down"
        }
    }
}

/// "Download" button of a page: progress in place, downloaded state, and an explanation if the administrator
/// does not allow it. For a series or a season, adds all of its episodes.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: Movie
    var seasonId: String?
    /// File chosen on the page, for an item that has several.
    var versionId: String?

    private var downloads: DownloadsModel { model.downloads }
    private var info: DownloadInfo? { downloads.info(for: item.id) }

    /// A series asks what to download (this season or everything).
    @State private var isAskingSeriesScope = false

    private var isAvailable: Bool { downloads.canDownload && !model.isServerUnreachable }

    var body: some View {
        Group {
            if let info, !item.isSeries {
                DetailCircleButton(
                    systemName: info.state == .completed ? "checkmark.circle.fill" : "arrow.down.circle",
                    tint: info.state == .completed ? Theme.Colors.reachable : .white,
                    caption: info.state == .completed ? tr("Downloaded") : "\(Int(info.fraction * 100)) %",
                    help: info.state == .completed ? tr("Downloaded — click to delete") : tr("Download: \(Int(info.fraction * 100))%"),
                    action: activate
                )
                // On the circle (at the top), not on circle + word.
                .overlay(alignment: .top) {
                    if info.state == .downloading || info.state == .queued {
                        DownloadProgressRing(fraction: info.fraction, state: info.state)
                            .frame(width: DetailCircleButton.diameter, height: DetailCircleButton.diameter)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                DetailCircleButton(
                    systemName: "arrow.down.circle",
                    caption: tr("Download"),
                    help: downloads.canDownload ? tr("Download to watch offline") : forbiddenHelp,
                    action: activate
                )
                .disabled(!isAvailable)
            }
        }
        .confirmationDialog("Download \(item.name)", isPresented: $isAskingSeriesScope) {
            if let seasonId {
                Button("Download this season") { downloads.downloadSeries(item.id, seasonId: seasonId) }
            }
            Button("Download the whole series") { downloads.downloadSeries(item.id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func activate() {
        if let info, !item.isSeries {
            if info.state == .completed { downloads.remove(item.id) } else if info.state == .failed { downloads.retry(item.id) }
            return
        }
        guard isAvailable else { return }
        if item.isSeries { isAskingSeriesScope = true } else { downloads.download([item], version: versionId) }
    }

    private var forbiddenHelp: String {
        tr("The server administrator does not allow downloads for this account.")
    }
}

func formatDuration(_ seconds: UInt64) -> String {
    if seconds >= 3600 { return tr("\(seconds / 3600) h \((seconds % 3600) / 60) min") }
    if seconds >= 60 { return "\(seconds / 60) min" }
    return "\(seconds) s"
}
