import SwiftUI

private let detailBackground = Theme.Colors.background

/// Detail page of an audiobook: large square cover, information, resume and playback.
struct AudioBookDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let item: Movie
    @State private var chapters: [AudiobookChapter] = []

    private var current: Movie { model.movie(id: item.id) ?? item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                // Narrow window: the cover goes above the text instead of squashing it.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 40) {
                        cover
                        info.frame(minWidth: 380)
                    }
                    VStack(alignment: .leading, spacing: 28) {
                        cover
                        info
                    }
                }

                if chapters.count > 1 {
                    VStack(alignment: .leading, spacing: 12) {
                        Divider().overlay(Theme.Colors.hairline)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Chapters")
                                .font(Theme.Typography.section)
                                .foregroundStyle(Theme.Colors.textPrimary)
                            Text("\(chapters.count)")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.Colors.textTertiary)
                                .monospacedDigit()
                        }
                        AudiobookChapterList(book: current, chapters: chapters, maxHeight: nil)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, 68)
            .padding(.bottom, 60)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { coverBackground }
        .task(id: current.id) {
            chapters = await model.chapters(for: current)
        }
        .onKeyPress(.space) {
            model.play(current, fromStart: false)
            return .handled
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(current.name)
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(3)

            if let people = current.starringText {
                Text(people)
                    .font(.title3)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }

            metaLine
            DetailInfoLine(parts: [], fileItemId: current.id)

            DetailRatingsRow(movie: current)

            if let overview = current.overview, !overview.isEmpty {
                ExpandableOverview(text: overview, lineLimit: 6, maxWidth: 640)
            }

            progressInfo
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncArtwork(
                    url: model.imageURL(current, .primary, height: 700),
                    blurHash: current.primaryBlurHash,
                    targetBlurHashSize: CGSize(width: 32, height: 32),
                    contentMode: .fill
                ) {
                    Theme.Colors.surface.overlay(
                        Image(systemName: "headphones").font(.system(size: 60)).foregroundStyle(Theme.Colors.textTertiary)
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
            .shadow(color: .black.opacity(0.5), radius: 16, x: 0, y: 8)
            .frame(width: 300, height: 300)
    }

    /// Background: the cover's BlurHash, already blurry by nature (no full-screen blur filter to recompute).
    private var coverBackground: some View {
        ZStack {
            detailBackground
            if let hash = current.primaryBlurHash, let image = renderBlurHash(blurHash: hash, width: 32, height: 32) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .opacity(colorScheme == .light ? 0.35 : 0.5)
                    .overlay(detailBackground.opacity(colorScheme == .light ? 0.78 : 0.55))
            }
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var metaLine: some View {
        HStack(spacing: 8) {
            Text(current.isMusicTrack ? "Music" : "Audiobook")
            if let year = current.productionYear {
                Text("·").foregroundStyle(Theme.Colors.textTertiary)
                Text(String(year))
            }
            if let duration = current.formattedDuration {
                Text("·").foregroundStyle(Theme.Colors.textTertiary)
                Text(duration)
            }
            ForEach(current.genres.prefix(2), id: \.self) { genre in
                Text("·").foregroundStyle(Theme.Colors.textTertiary)
                Text(genre)
            }
        }
        .font(.subheadline)
        .foregroundStyle(Theme.Colors.textSecondary)
    }

    @ViewBuilder
    private var progressInfo: some View {
        if let fraction = current.playbackFraction, current.resumeSeconds > 0 {
            VStack(alignment: .leading, spacing: 6) {
                ProgressBar(fraction: fraction).frame(width: 320)
                Text("Resume at \(Self.clock(current.resumeSeconds)) · \(Int(fraction * 100))% listened")
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 14) {
            PlayButton(title: current.resumeSeconds > 0 ? "Resume" : "Listen") { play(fromStart: false) }
                .keyboardShortcut(.defaultAction) // Return plays

            if current.resumeSeconds > 0 {
                DetailCircleButton(systemName: "arrow.counterclockwise", caption: "Restart", help: "Listen from the beginning") {
                    play(fromStart: true)
                }
            }

            DetailCircleButton(
                systemName: current.isWatched ? "checkmark.circle.fill" : "checkmark",
                tint: current.isWatched ? Theme.Colors.watched : .white,
                caption: "Listened",
                help: current.isWatched ? "Mark as not listened" : "Mark as listened",
                action: toggleWatched
            )

            DownloadButton(item: current)
        }
        .padding(.top, 6)
    }

    private func play(fromStart: Bool) { model.play(current, fromStart: fromStart) }
    private func toggleWatched() { Task { await model.toggleWatched(current) } }

    /// 3725 s -> "1 h 02 min 05 s".
    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d h %02d min %02d s", h, m, s) : String(format: "%d min %02d s", m, s)
    }
}

/// Page of an item that groups others (author, book collection, multi-part audiobook, box set, folder).
/// Automatically renders a rich Proposition 1 layout for audiobook authors/collections/multi-part books,
/// and keeps a clean poster grid for generic movie collections or photo folders.
struct FolderDetailView: View {
    @Environment(AppModel.self) private var model
    let folder: Movie

    @State private var children: [Movie] = []
    @State private var audiobookShelf: AudiobookShelf?
    @State private var selectedCollectionId: String? = nil
    @State private var isLoading = true

    private var current: Movie { model.movie(id: folder.id) ?? folder }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if isLoading {
                    folderHeader(subtitle: nil)
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
                } else if children.isEmpty {
                    folderHeader(subtitle: nil)
                    emptyFolderView
                } else if let shelf = audiobookShelf {
                    if let singleBookParts = shelf.directBookParts {
                        MultiPartAudiobookView(book: current, parts: singleBookParts)
                    } else {
                        audiobookAuthorBody(shelf)
                    }
                } else {
                    folderHeader(subtitle: children.count > 1 ? "\(children.count) items" : "1 item")
                    genericPosterGrid
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, 74)
            .padding(.bottom, 64)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { detailBackground.ignoresSafeArea() }
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .task(id: folder.id) { await reloadChildren() }
    }

    private func folderHeader(subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current.name)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(2)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }

            if let overview = current.overview, !overview.isEmpty {
                ExpandableOverview(text: overview, lineLimit: 3, maxWidth: 720)
                    .padding(.top, 4)
            }
        }
    }

    private var emptyFolderView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(EmptyStateText.message(
                isOffline: model.isServerUnreachable,
                offline: "Offline: the content of this folder has not been saved on this Mac.",
                online: "This folder is empty."))
                .foregroundStyle(Theme.Colors.textSecondary)
            Button("Try again") { Task { await reloadChildren() } }
        }
        .padding(.top, 20)
    }

    private var genericPosterGrid: some View {
        let ratio = Movie.commonCardAspectRatio(of: children)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 20, alignment: .top)], spacing: 24) {
            ForEach(children, id: \.id) { child in
                RouteLink(value: Route.movie(child.id)) {
                    PosterCard(movie: child, aspectRatio: ratio)
                }
                .buttonStyle(CardButtonStyle())
            }
        }
    }

    @ViewBuilder
    private func audiobookAuthorBody(_ shelf: AudiobookShelf) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom, spacing: 16) {
                folderHeader(subtitle: shelf.summaryLine)
                Spacer(minLength: 12)
            }

            if !shelf.collections.isEmpty {
                collectionFilterBar(shelf)
            }

            if !shelf.books.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    if !shelf.ebooks.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Audiobooks")
                                .font(Theme.Typography.section)
                                .foregroundStyle(Theme.Colors.textPrimary)
                            Text("\(shelf.books.count)")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.Colors.textTertiary)
                                .monospacedDigit()
                        }
                    }

                    let visibleBooks = shelf.books(forCollectionId: selectedCollectionId)
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(visibleBooks) { entry in
                            AudiobookInlineCard(
                                entry: entry,
                                showCollectionLabel: selectedCollectionId == nil && !shelf.collections.isEmpty
                            )
                        }
                    }
                }
            }

            if !shelf.ebooks.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Divider().overlay(Theme.Colors.hairline)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Books")
                            .font(Theme.Typography.section)
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Text("\(shelf.ebooks.count)")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .monospacedDigit()
                    }
                    let ratio = Movie.commonCardAspectRatio(of: shelf.ebooks)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Theme.Layout.posterWidth, maximum: Theme.Layout.posterWidth), spacing: 20)],
                        alignment: .leading, spacing: 24
                    ) {
                        ForEach(shelf.ebooks, id: \.id) { item in
                            RouteLink(value: Route.movie(item.id)) {
                                PosterCard(movie: item, aspectRatio: ratio)
                            }
                            .buttonStyle(CardButtonStyle())
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func collectionFilterBar(_ shelf: AudiobookShelf) -> some View {
        FlowLayout(spacing: 8) {
            collectionPill(title: "All (\(shelf.books.count))", isSelected: selectedCollectionId == nil) {
                withAnimation(Theme.Motion.standard) { selectedCollectionId = nil }
            }
            ForEach(shelf.collections) { collection in
                let count = shelf.books.filter { $0.collectionId == collection.id }.count
                collectionPill(title: "\(collection.name) (\(count))", isSelected: selectedCollectionId == collection.id) {
                    withAnimation(Theme.Motion.standard) { selectedCollectionId = collection.id }
                }
            }
            let standaloneCount = shelf.books.filter { $0.collectionId == nil }.count
            if standaloneCount > 0 {
                collectionPill(
                    title: "Standalone (\(standaloneCount))",
                    isSelected: selectedCollectionId == AudiobookShelf.standaloneFilterId
                ) {
                    withAnimation(Theme.Motion.standard) { selectedCollectionId = AudiobookShelf.standaloneFilterId }
                }
            }
        }
    }

    private func collectionPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Theme.Colors.accentForeground : Theme.Colors.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    if isSelected {
                        Capsule().fill(Theme.Colors.accent)
                    } else {
                        Capsule()
                            .fill(Theme.Colors.surface)
                            .overlay(Capsule().strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
                    }
                }
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func reloadChildren() async {
        isLoading = true
        selectedCollectionId = nil
        let sort = current.isMusicAlbum ? "ParentIndexNumber,IndexNumber,SortName" : "SortName"
        let loaded = await model.children(of: folder.id, sortBy: sort)
        children = loaded

        let inBooksLibrary = model.currentLibrary?.collectionType?.lowercased() == "books"
        let hasAudioChild = loaded.contains(where: \.isAudio)
        let shouldInspectAudio = inBooksLibrary || hasAudioChild || current.itemType?.caseInsensitiveCompare("Folder") == .orderedSame

        if shouldInspectAudio && !loaded.isEmpty {
            // Load direct children of subfolders in parallel so we distinguish Collections vs Multi-part Books.
            let containerChildren = loaded.filter(\.isContainer)
            var subById: [String: [Movie]] = [:]
            if !containerChildren.isEmpty {
                subById = await withTaskGroup(of: (String, [Movie]).self) { group in
                    for child in containerChildren {
                        group.addTask {
                            let items = await model.children(of: child.id, sortBy: "ParentIndexNumber,IndexNumber,SortName")
                            return (child.id, items)
                        }
                    }
                    var map: [String: [Movie]] = [:]
                    for await (id, items) in group { map[id] = items }
                    return map
                }
            }

            // If a collection itself contains multi-file book subfolders, preload their parts too.
            let nestedBookFolders = subById.values.flatMap { $0 }.filter(\.isContainer)
            if !nestedBookFolders.isEmpty {
                let nestedMap: [String: [Movie]] = await withTaskGroup(of: (String, [Movie]).self) { group in
                    for bookFolder in nestedBookFolders {
                        group.addTask {
                            let items = await model.children(of: bookFolder.id, sortBy: "ParentIndexNumber,IndexNumber,SortName")
                            return (bookFolder.id, items)
                        }
                    }
                    var map: [String: [Movie]] = [:]
                    for await (id, items) in group { map[id] = items }
                    return map
                }
                subById.merge(nestedMap) { _, new in new }
            }

            let built = AudiobookShelfBuilder.build(
                folder: current,
                children: loaded,
                subChildrenById: subById
            )
            audiobookShelf = built
        } else {
            audiobookShelf = nil
        }

        isLoading = false
    }
}

/// Proposition 1 single multi-part audiobook view (when opened directly from Home or Search):
/// square cover + actions on the left, scrollable clickable parts list directly on the right.
private struct MultiPartAudiobookView: View {
    @Environment(AppModel.self) private var model
    let book: Movie
    let parts: [Movie]
    @State private var embeddedChapters: [AudiobookChapter] = []

    private var singleFile: Movie? {
        parts.count == 1 ? (model.movie(id: parts[0].id) ?? parts[0]) : nil
    }

    private var resumeIndex: Int {
        if let active = PlaybackChooser.next(from: parts),
           let idx = parts.firstIndex(where: { $0.id == active.id }) {
            return idx
        }
        return 0
    }

    private var progressFraction: Double? {
        AudiobookShelfBuilder.combinedProgress(of: parts)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 36) {
                coverColumn.frame(width: 220)
                listColumn.frame(minWidth: 380)
            }
            VStack(alignment: .leading, spacing: 24) {
                coverColumn.frame(width: 220)
                listColumn
            }
        }
        .task(id: singleFile?.id) {
            guard let file = singleFile else {
                embeddedChapters = []
                return
            }
            embeddedChapters = await model.chapters(for: file)
        }
    }

    @ViewBuilder
    private var listColumn: some View {
        if let file = singleFile, embeddedChapters.count > 1 {
            AudiobookChapterList(book: file, chapters: embeddedChapters, maxHeight: nil)
        } else {
            AudioTrackList(tracks: parts, maxHeight: nil, showProgress: true)
        }
    }

    private var coverColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    AsyncArtwork(
                        url: model.imageURL(book, .primary, height: 600),
                        blurHash: book.primaryBlurHash,
                        targetBlurHashSize: CGSize(width: 32, height: 32),
                        contentMode: .fill
                    ) {
                        Theme.Colors.surface.overlay(
                            Image(systemName: "headphones")
                                .font(.system(size: 52))
                                .foregroundStyle(Theme.Colors.textTertiary)
                        )
                    }
                    .artworkAlignment(.top)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .strokeBorder(Theme.Colors.hairline, lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.32), radius: 18, y: 8)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(3)

                let countLabel = embeddedChapters.count > 1
                    ? "\(embeddedChapters.count) chapters"
                    : (parts.count == 1 ? "1 part" : "\(parts.count) parts")
                let meta = [
                    book.productionYear.map(String.init),
                    countLabel,
                    AudioDurationFormatter.totalDuration(of: parts)
                ].compactMap { $0 }
                Text(meta.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }

            if let fraction = progressFraction, fraction > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressBar(fraction: fraction)
                    Text("\(Int((fraction * 100).rounded()))% listened")
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }

            HStack(spacing: 12) {
                PlayButton(title: (progressFraction ?? 0) > 0 ? "Resume" : "Listen") {
                    model.playAudioQueue(parts, startingAt: resumeIndex)
                }
                if (progressFraction ?? 0) > 0 {
                    DetailCircleButton(systemName: "arrow.counterclockwise", help: "Listen from the beginning") {
                        model.playAudioQueue(parts, startingAt: 0)
                    }
                }
            }
            .padding(.top, 4)
        }
    }
}

/// Proposition 1 rich horizontal audiobook card (cover left + details, progress, actions & expandable parts right).
private struct AudiobookInlineCard: View {
    @Environment(AppModel.self) private var model
    let entry: AudiobookShelfItem
    let showCollectionLabel: Bool

    @State private var isExpanded = false
    @State private var isCoverHovered = false
    @State private var chapters: [AudiobookChapter] = []

    private var currentBook: Movie { model.movie(id: entry.book.id) ?? entry.book }

    private var currentParts: [Movie] {
        entry.parts.map { model.movie(id: $0.id) ?? $0 }
    }

    /// Underlying single playable audio file (whether the card is a `.m4b` directly or a folder wrapping one).
    private var singlePlayableFile: Movie? {
        if currentParts.count == 1, currentParts[0].isAudio { return currentParts[0] }
        return currentBook.isAudio ? currentBook : nil
    }

    private var progressFraction: Double? {
        if currentParts.count > 1 {
            return AudiobookShelfBuilder.combinedProgress(of: currentParts)
        }
        return (singlePlayableFile ?? currentBook).playbackFraction
    }

    private var totalDuration: String? {
        if currentParts.count > 1 {
            return AudioDurationFormatter.totalDuration(of: currentParts)
        }
        return (singlePlayableFile ?? currentBook).formattedDuration
    }

    private var hasStarted: Bool {
        if let f = progressFraction, f > 0, f < 0.99 { return true }
        return (singlePlayableFile ?? currentBook).resumeSeconds > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 22) {
                coverThumbnail
                infoColumn
            }

            if isExpanded && currentParts.count > 1 {
                Divider().overlay(Theme.Colors.hairline)
                AudioTrackList(tracks: currentParts, maxHeight: 240, showProgress: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if isExpanded, let file = singlePlayableFile, chapters.count > 1 {
                Divider().overlay(Theme.Colors.hairline)
                AudiobookChapterList(book: file, chapters: chapters, maxHeight: 240)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.Colors.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.Colors.hairline, lineWidth: 0.8)
                )
        )
        .task(id: singlePlayableFile?.id) {
            guard currentParts.count <= 1, let file = singlePlayableFile else {
                chapters = []
                return
            }
            chapters = await model.chapters(for: file)
        }
    }

    private var coverThumbnail: some View {
        Button(action: playBook) {
            ZStack {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        AsyncArtwork(
                            url: model.imageURL(currentBook, .primary, height: 400),
                            blurHash: currentBook.primaryBlurHash,
                            targetBlurHashSize: CGSize(width: 32, height: 32),
                            contentMode: .fill
                        ) {
                            Theme.Colors.surfaceHover.overlay(
                                Image(systemName: "headphones")
                                    .font(.system(size: 36))
                                    .foregroundStyle(Theme.Colors.textTertiary)
                            )
                        }
                        .artworkAlignment(.top)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .strokeBorder(
                                isCoverHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline,
                                lineWidth: isCoverHovered ? 1.4 : 0.7
                            )
                    )
            }
            .overlay(alignment: .bottomTrailing) {
                if isCoverHovered {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .offset(x: 1)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.96)))
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                        .padding(8)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(width: 140, height: 140)
            .scaleEffect(isCoverHovered ? 1.02 : 1)
            .animation(Theme.Motion.hover, value: isCoverHovered)
        }
        .buttonStyle(.plain)
        .onHover { isCoverHovered = $0 }
        .help(hasStarted ? "Resume \(currentBook.name)" : "Listen to \(currentBook.name)")
    }

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showCollectionLabel, let collection = entry.collectionName {
                Text(collection.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(currentBook.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let totalDuration {
                    Text(totalDuration)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }

            let structureLabel: String? = if currentParts.count > 1 {
                "\(currentParts.count) parts"
            } else if chapters.count > 1 {
                "\(chapters.count) chapters"
            } else {
                (singlePlayableFile ?? currentBook).container?.uppercased()
            }
            let metaParts = [
                currentBook.productionYear.map(String.init),
                structureLabel,
                currentBook.starringText
            ].compactMap { $0 }.filter { !$0.isEmpty }
            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
            }

            if let overview = currentBook.overview, !overview.isEmpty {
                Text(overview)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(2)
                    .lineSpacing(3)
            }

            if let fraction = progressFraction, fraction > 0 {
                HStack(spacing: 10) {
                    ProgressBar(fraction: fraction).frame(maxWidth: 220)
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .padding(.top, 2)
            }

            HStack(spacing: 10) {
                PlayButton(title: hasStarted ? "Resume" : "Listen", action: playBook)

                if hasStarted {
                    Button {
                        if currentParts.count > 1 {
                            model.playAudioQueue(currentParts, startingAt: 0)
                        } else {
                            model.play(currentBook, fromStart: true)
                        }
                    } label: {
                        Label("Restart", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Theme.Colors.surfaceHover))
                    }
                    .buttonStyle(PressableButtonStyle())
                }

                if currentParts.count > 1 {
                    expandToggleButton(label: "Parts (\(currentParts.count))")
                } else if chapters.count > 1 {
                    expandToggleButton(label: "Chapters (\(chapters.count))")
                    detailsPillButton
                } else {
                    detailsPillButton
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func expandToggleButton(label: String) -> some View {
        Button {
            withAnimation(Theme.Motion.standard) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(Theme.Colors.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(Theme.Colors.surface)
                    .overlay(Capsule().strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
            )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var detailsPillButton: some View {
        RouteLink(value: Route.movie((singlePlayableFile ?? currentBook).id)) {
            Text("Details")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(Theme.Colors.surface)
                        .overlay(Capsule().strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func playBook() {
        if currentParts.count > 1 {
            let idx = PlaybackChooser.next(from: currentParts)
                .flatMap { next in currentParts.firstIndex(where: { $0.id == next.id }) } ?? 0
            model.playAudioQueue(currentParts, startingAt: idx)
        } else {
            model.play(singlePlayableFile ?? currentBook, fromStart: false)
        }
    }
}

/// Clickable embedded chapters list for single-file audiobooks, styled identically to `AudioTrackList`.
struct AudiobookChapterList: View {
    @Environment(AppModel.self) private var model
    let book: Movie
    let chapters: [AudiobookChapter]
    var maxHeight: CGFloat? = 240

    private var currentResumeSeconds: Double {
        (model.movie(id: book.id) ?? book).resumeSeconds
    }

    private var isBookCompleted: Bool {
        (model.movie(id: book.id) ?? book).isWatched
    }

    private var activeChapterIndex: Int? {
        guard currentResumeSeconds > 0, !isBookCompleted else { return nil }
        return chapters.lastIndex { $0.startSeconds <= currentResumeSeconds + 0.5 }
    }

    var body: some View {
        let content = LazyVStack(spacing: 2) {
            ForEach(chapters) { chapter in
                AudiobookChapterRow(
                    chapter: chapter,
                    isCurrent: activeChapterIndex == chapter.index,
                    isListened: isChapterListened(chapter)
                ) {
                    model.play(book, fromStart: false, startSeconds: chapter.startSeconds)
                }
            }
        }

        if let maxHeight, chapters.count > 6 {
            ScrollView { content.padding(.trailing, 4) }
                .frame(maxHeight: maxHeight)
        } else {
            content
        }
    }

    private func isChapterListened(_ chapter: AudiobookChapter) -> Bool {
        if isBookCompleted { return true }
        guard let active = activeChapterIndex else { return false }
        return chapter.index < active
    }
}

private struct AudiobookChapterRow: View {
    let chapter: AudiobookChapter
    let isCurrent: Bool
    let isListened: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if isHovered {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    } else if isCurrent {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    } else if isListened {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    } else {
                        Text("\(chapter.index + 1)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                }
                .frame(width: 28, alignment: .trailing)

                VStack(alignment: .leading, spacing: 2) {
                    Text(chapter.name)
                        .font(.system(size: 13.5, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isListened && !isCurrent ? Theme.Colors.textSecondary : Theme.Colors.textPrimary)
                        .lineLimit(1)
                    if isCurrent {
                        Text("Current chapter")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                }

                Spacer(minLength: 12)

                Text(formatPlayerTime(chapter.startSeconds))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .monospacedDigit()

                if let duration = chapter.durationSeconds {
                    Text(formatPlayerTime(duration))
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .monospacedDigit()
                        .frame(minWidth: 52, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isCurrent { return Theme.Colors.surfaceSelected }
        if isHovered { return Theme.Colors.surfaceHover }
        return .clear
    }
}

// MARK: - Audiobook Shelf Model (Pure & Testable)

struct AudiobookCollection: Identifiable, Equatable {
    let id: String
    let name: String
}

struct AudiobookShelfItem: Identifiable, Equatable {
    let book: Movie
    let parts: [Movie]
    let collectionId: String?
    let collectionName: String?
    var id: String { book.id }
}

struct AudiobookShelf: Equatable {
    static let standaloneFilterId = "__standalone__"

    let collections: [AudiobookCollection]
    let books: [AudiobookShelfItem]
    /// Non-audio eBooks (`Book`) or pure eBook subfolders sitting alongside audiobooks under the same author.
    let ebooks: [Movie]
    /// Non-nil when the opened folder is itself a single multi-part audiobook (contains only chapter files).
    let directBookParts: [Movie]?

    var summaryLine: String {
        var parts: [String] = []
        if !collections.isEmpty {
            parts.append(collections.count == 1 ? "1 collection" : "\(collections.count) collections")
        }
        if !books.isEmpty {
            parts.append(books.count == 1 ? "1 audiobook" : "\(books.count) audiobooks")
        }
        if !ebooks.isEmpty {
            parts.append(ebooks.count == 1 ? "1 book" : "\(ebooks.count) books")
        }
        return parts.joined(separator: " · ")
    }

    func books(forCollectionId filterId: String?) -> [AudiobookShelfItem] {
        guard let filterId else { return books }
        if filterId == Self.standaloneFilterId {
            return books.filter { $0.collectionId == nil }
        }
        return books.filter { $0.collectionId == filterId }
    }
}

enum AudiobookShelfBuilder {
    /// Classifies a folder's hierarchy into either a direct multi-part audiobook, an author/collections shelf
    /// (cleanly separating audiobooks from any eBooks under the same author), or `nil` when the folder
    /// contains zero audio items (e.g. a pure eBooks library, Movie BoxSet, or PhotoAlbum).
    static func build(
        folder: Movie,
        children: [Movie],
        subChildrenById: [String: [Movie]]
    ) -> AudiobookShelf? {
        guard !children.isEmpty else { return nil }

        let allDescendants = children + subChildrenById.values.flatMap { $0 }
        guard allDescendants.contains(where: \.isAudio) else { return nil }

        // 1. No subfolders: either a direct multi-part audiobook, standalone audiobooks, or mixed files.
        if !children.contains(where: \.isContainer) {
            let audioChildren = children.filter(\.isAudio)
            let ebookChildren = children.filter { !$0.isAudio }
            let grouped = AudiobookGrouping.books(inside: folder, children: audioChildren)
            if ebookChildren.isEmpty, grouped.count == 1, grouped[0].id == folder.id {
                return AudiobookShelf(collections: [], books: [], ebooks: [], directBookParts: audioChildren)
            }
            let audioItems = audioChildren.map {
                AudiobookShelfItem(book: $0, parts: [$0], collectionId: nil, collectionName: nil)
            }
            return AudiobookShelf(collections: [], books: audioItems, ebooks: ebookChildren, directBookParts: nil)
        }

        // 2. Author or mixed folder: separate audiobook collections/books from non-audio eBooks/folders.
        var collections: [AudiobookCollection] = []
        var items: [AudiobookShelfItem] = []
        var ebooks: [Movie] = []

        func containsAudio(in container: Movie) -> Bool {
            let sub = subChildrenById[container.id] ?? []
            if sub.contains(where: \.isAudio) { return true }
            return sub.filter(\.isContainer).contains { (subChildrenById[$0.id] ?? []).contains(where: \.isAudio) }
        }

        for child in children {
            if !child.isContainer {
                if child.isAudio {
                    items.append(AudiobookShelfItem(book: child, parts: [child], collectionId: nil, collectionName: nil))
                } else {
                    ebooks.append(child)
                }
                continue
            }

            if !containsAudio(in: child) {
                ebooks.append(child)
                continue
            }

            let sub = subChildrenById[child.id] ?? []
            // A book folder wrapping a single audio file (e.g. `The Hobbit / The Hobbit.m4b`) is one standalone book,
            // not a 1-book collection pill.
            if sub.count == 1, sub[0].isAudio {
                let singleFile = sub[0]
                let displayBook = singleFile.imageTag(.primary) != nil ? singleFile : child
                items.append(AudiobookShelfItem(
                    book: displayBook,
                    parts: [singleFile],
                    collectionId: nil,
                    collectionName: nil
                ))
                continue
            }

            let grouped = AudiobookGrouping.books(inside: child, children: sub)
            if grouped.count == 1 && grouped[0].id == child.id {
                // `child` is a single multi-part audiobook folder (e.g. `Les Robots` containing MP3 chapters).
                let audioParts = sub.filter(\.isAudio)
                items.append(AudiobookShelfItem(
                    book: child,
                    parts: audioParts.isEmpty ? [child] : audioParts,
                    collectionId: nil,
                    collectionName: nil
                ))
            } else {
                // `child` is a Collection/Series folder: split any audio books from eBooks cleanly.
                var collectionAudioItems: [AudiobookShelfItem] = []
                for entry in grouped {
                    if entry.isContainer {
                        let nestedAudio = (subChildrenById[entry.id] ?? []).filter(\.isAudio)
                        if !nestedAudio.isEmpty {
                            let display = nestedAudio.count == 1 && nestedAudio[0].imageTag(.primary) != nil ? nestedAudio[0] : entry
                            collectionAudioItems.append(AudiobookShelfItem(
                                book: display,
                                parts: nestedAudio,
                                collectionId: child.id,
                                collectionName: child.name
                            ))
                        } else {
                            ebooks.append(entry)
                        }
                    } else if entry.isAudio {
                        collectionAudioItems.append(AudiobookShelfItem(
                            book: entry,
                            parts: [entry],
                            collectionId: child.id,
                            collectionName: child.name
                        ))
                    } else {
                        ebooks.append(entry)
                    }
                }
                if !collectionAudioItems.isEmpty {
                    collections.append(AudiobookCollection(id: child.id, name: child.name))
                    items.append(contentsOf: collectionAudioItems)
                }
            }
        }

        return AudiobookShelf(collections: collections, books: items, ebooks: ebooks, directBookParts: nil)
    }

    /// Combined listening progress across all parts of a multi-file audiobook (0.0...1.0).
    static func combinedProgress(of parts: [Movie]) -> Double? {
        guard !parts.isEmpty else { return nil }
        let totalTicks = parts.compactMap(\.runTimeTicks).reduce(0, +)
        if totalTicks > 0 {
            var listened: Double = 0
            for part in parts {
                let dur = Double(part.runTimeTicks ?? 0)
                if part.isWatched {
                    listened += dur
                } else if let pos = part.userData?.playbackPositionTicks, pos > 0 {
                    listened += min(Double(pos), dur)
                }
            }
            let fraction = listened / Double(totalTicks)
            return fraction > 0 ? min(max(fraction, 0), 1) : nil
        }
        let completed = parts.filter(\.isWatched).count
        return completed > 0 ? Double(completed) / Double(parts.count) : nil
    }
}
