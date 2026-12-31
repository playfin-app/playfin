import SwiftUI

/// Page of a playlist: its content in its order, films and episodes as well as songs. Its owner (or whoever they allowed)
/// can reorder it by dragging a row, remove items, rename it and delete it.
struct PlaylistDetailView: View {
    @Environment(AppModel.self) private var model
    let playlist: Movie

    /// A place in the list. The server gives the same identifier to an item present twice: its rank tells them apart.
    struct Row: Identifiable, Equatable {
        let entry: PlaylistEntry
        let occurrence: Int
        var id: String { "\(entry.entryId)#\(occurrence)" }

        static func == (a: Row, b: Row) -> Bool { a.id == b.id && a.entry.item == b.entry.item }

        static func rows(_ entries: [PlaylistEntry]) -> [Row] {
            var count: [String: Int] = [:]
            return entries.map { entry in
                let occurrence = count[entry.entryId, default: 0]
                count[entry.entryId] = occurrence + 1
                return Row(entry: entry, occurrence: occurrence)
            }
        }
    }

    /// A `List` adds 8 points on each side of its rows.
    private static let margin = Theme.Spacing.screenMargin - 8

    @State private var rows: [Row] = []
    @State private var isLoading = true
    @State private var hasFailed = false
    @State private var canEdit = false
    /// New name just given, before the server's lists are read again.
    @State private var newName: String?
    @State private var isRenaming = false
    @State private var typedName = ""
    @State private var isConfirmingDeletion = false
    @State private var isChoosingPicture = false
    @State private var isImportingPhoto = false
    @State private var isSavingPhoto = false
    /// Changes leave one at a time, in order: each place depends on the change before.
    @State private var lastChange: Task<Void, Never>?
    @State private var pendingChanges = 0
    @State private var isShown = true

    private var current: Movie { model.movie(id: playlist.id) ?? playlist }
    private var name: String { newName ?? current.name }
    private var items: [Movie] { rows.map(\.entry.item) }
    private var isEditable: Bool { canEdit && !model.isServerUnreachable }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 74, leading: Self.margin, bottom: 18, trailing: Self.margin))
            content
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 1, leading: Self.margin, bottom: 1, trailing: Self.margin))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, model.musicPlayback == nil ? 64 : 140, for: .scrollContent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.background.ignoresSafeArea())
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .task(id: playlist.id) {
            await load()
            await model.loadListRights()
            canEdit = (try? await model.client?.canEditPlaylist(playlistId: playlist.id)) ?? false
        }
        // Changed from elsewhere (an item added from a menu). Our own changes read the list again by themselves.
        .onChange(of: model.listsRevision) { _, _ in if pendingChanges == 0 { Task { await load() } } }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .alert("Rename the playlist", isPresented: $isRenaming) {
            TextField("Name", text: $typedName)
            Button("Rename", action: rename).disabled(typedName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Picture of the playlist", isPresented: $isChoosingPicture) {
            Button("Choose a photo…") { isImportingPhoto = true }
            if hasPhoto { Button("Use the covers of its titles", action: removePhoto) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.listRights?.pictures == true
                ? "The photo will be visible to everyone who can see this playlist."
                : "Only an administrator can change a picture on the server: your photo will be visible on this Mac only.")
        }
        .fileImporter(isPresented: $isImportingPhoto, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { setPhoto(from: url) }
        }
        .confirmationDialog("Delete “\(name)”?", isPresented: $isConfirmingDeletion) {
            Button("Delete the playlist", role: .destructive, action: deletePlaylist)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The list is deleted from the server for good. The videos and songs it contains are kept.")
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 24) {
            picture
            VStack(alignment: .leading, spacing: 8) {
                Text("PLAYLIST").font(.caption.weight(.semibold)).foregroundStyle(Theme.Colors.textTertiary)
                Text(name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)
                if !rows.isEmpty {
                    Text(PlaylistText.summary(of: items)).font(.subheadline).foregroundStyle(Theme.Colors.textSecondary)
                }
                if let overview = current.cleanOverview {
                    ExpandableOverview(text: overview, lineLimit: 3, maxWidth: 720).padding(.top, 4)
                }
            }
            Spacer(minLength: 16)
            HStack(spacing: 12) {
                if !rows.isEmpty {
                    PlayButton(title: "Play") { model.playList(items) }
                    DetailCircleButton(systemName: "shuffle", caption: "Shuffle", help: "Play in a random order") {
                        model.playList(items, shuffle: true)
                    }
                }
                if isEditable {
                    DetailCircleButton(systemName: "photo", caption: "Picture", help: "Choose the picture of the playlist") {
                        isChoosingPicture = true
                    }
                    .disabled(isSavingPhoto)
                    DetailCircleButton(systemName: "pencil", caption: "Rename", help: "Rename the playlist") {
                        typedName = name
                        isRenaming = true
                    }
                    DetailCircleButton(systemName: "trash", caption: "Delete", help: "Delete the playlist") { isConfirmingDeletion = true }
                }
            }
            .fixedSize()
        }
    }

    private var hasPhoto: Bool { model.picture(of: current) != .covers }

    /// Its owner clicks on it to choose another one.
    private var picture: some View {
        Button { isChoosingPicture = true } label: {
            PlaylistArtwork(playlist: current)
                .frame(width: 168, height: 168)
                .overlay { if isSavingPhoto { ZStack { Color.black.opacity(0.5); ProgressView().controlSize(.small) } } }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
                .shadow(color: .black.opacity(0.32), radius: 16, y: 7)
        }
        .buttonStyle(PressableButtonStyle())
        .allowsHitTesting(isEditable && !isSavingPhoto)
        .help(isEditable ? "Change the picture" : "")
        .accessibilityLabel(isEditable ? "Change the picture of the playlist" : "Picture of the playlist")
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && rows.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
        } else if rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(hasFailed ? "The content of this playlist could not be read." : "This playlist is empty. Right-click a title to add it.")
                    .foregroundStyle(Theme.Colors.textSecondary)
                if hasFailed { Button("Try again") { Task { await load() } } }
            }
            .padding(.top, 8)
        } else {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                PlaylistRow(item: row.entry.item, position: index + 1, isMovable: isEditable) { model.playList(items, startingAt: index) }
                    .contextMenu { menu(for: row, at: index) }
            }
            .onMove(perform: isEditable ? { source, destination in
                guard let index = source.first else { return }
                move(from: index, to: ListOrder.finalIndex(from: index, droppedAt: destination))
            } : nil)
        }
    }

    @ViewBuilder
    private func menu(for row: Row, at index: Int) -> some View {
        Button("Play", systemImage: "play.fill") { model.playList(items, startingAt: index) }
        WatchedMenuItems(movie: row.entry.item)
        AddToListMenuItem(movie: row.entry.item)
        if isEditable {
            Divider()
            Button("Move to the top", systemImage: "arrow.up.to.line") { move(from: index, to: 0) }.disabled(index == 0)
            Button("Move up", systemImage: "arrow.up") { move(from: index, to: index - 1) }.disabled(index == 0)
            Button("Move down", systemImage: "arrow.down") { move(from: index, to: index + 1) }.disabled(index == rows.count - 1)
            Divider()
            Button("Remove from the playlist", systemImage: "minus.circle") { remove(row) }
        }
        Divider()
        RouteLink("Details", value: Route.movie(row.entry.item.id))
    }

    // MARK: Actions

    private func load() async {
        let entries = await model.playlistEntries(of: playlist.id)
        guard !Task.isCancelled else { return }
        isLoading = false
        hasFailed = entries == nil
        if let entries { rows = Row.rows(entries) }
    }

    private func move(from source: Int, to destination: Int) {
        guard rows.indices.contains(source), rows.indices.contains(destination), source != destination else { return }
        let row = rows.remove(at: source)
        rows.insert(row, at: destination)
        change { try await $0.moveInPlaylist(playlistId: playlist.id, entryId: row.entry.entryId, newIndex: UInt32(destination)) }
    }

    private func remove(_ row: Row) {
        withAnimation(Theme.Motion.standard) { rows.removeAll { $0.id == row.id } }
        change { try await $0.removeFromPlaylist(playlistId: playlist.id, entryIds: [row.entry.entryId]) }
    }

    /// The list already shows the change. Once the last one is done, the real list is read again: a change may have been
    /// refused, and the server does not tell an item present twice apart.
    private func change(_ work: @escaping @MainActor (JellyfinClient) async throws -> Void) {
        pendingChanges += 1
        let previous = lastChange
        lastChange = Task {
            await previous?.value
            if let failure = await model.changeList(.playlist, work) { model.offlineAlertMessage = failure }
            pendingChanges -= 1
            if pendingChanges == 0 { await load() }
        }
    }

    private func setPhoto(from url: URL) {
        isSavingPhoto = true
        Task {
            defer { isSavingPhoto = false }
            let data = await Task.detached { () -> Data? in
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }.value
            guard let data else { model.offlineAlertMessage = "This file could not be read."; return }
            if let failure = await model.setPhoto(data, of: playlist.id) { model.offlineAlertMessage = failure }
        }
    }

    private func removePhoto() {
        isSavingPhoto = true
        Task {
            defer { isSavingPhoto = false }
            if let failure = await model.removePhoto(of: playlist.id) { model.offlineAlertMessage = failure }
        }
    }

    private func rename() {
        let name = typedName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != self.name else { return }
        let before = newName
        newName = name
        Task {
            if let failure = await model.changeList(.playlist, { try await $0.renamePlaylist(playlistId: playlist.id, name: name) }) {
                newName = before
                model.offlineAlertMessage = failure
            }
        }
    }

    private func deletePlaylist() {
        Task {
            if let failure = await model.changeList(.playlist, { try await $0.deletePlaylist(playlistId: playlist.id) }) {
                model.offlineAlertMessage = failure
                return
            }
            model.forgetPhoto(of: playlist.id)
            if isShown {
                // Unless another page was opened meanwhile: this is not the one to close.
                model.requestGoBack()
            }
        }
    }
}

/// Texts of a playlist (pure functions, tested).
enum PlaylistText {
    /// "12 items · 18 hr 25 min".
    static func summary(of items: [Movie]) -> String {
        [items.count == 1 ? "1 item" : "\(items.count) items", AudioDurationFormatter.totalDuration(of: items)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Second line of a row: "The Explorers · S1:E2", "2011".
    static func details(of item: Movie) -> String {
        if let series = item.seriesName, !series.isEmpty {
            var parts = [series]
            if let season = item.parentIndexNumber, let episode = item.indexNumber { parts.append("S\(season):E\(episode)") }
            return parts.joined(separator: " · ")
        }
        return item.productionYear.map(String.init) ?? ""
    }
}

/// A row of a playlist. A click opens the page of a video, and plays a song (as in an album). The button on the picture
/// plays the list from there.
private struct PlaylistRow: View {
    @Environment(AppModel.self) private var model
    let item: Movie
    let position: Int
    let isMovable: Bool
    let onPlay: () -> Void
    @State private var isHovered = false

    private var current: Movie { model.changedItems[item.id] ?? item }
    private var isPlaying: Bool { model.playback?.movie.id == item.id || model.musicPlayback?.movie.id == item.id }
    private var pictureSize: CGSize { item.isAudio ? CGSize(width: 46, height: 46) : CGSize(width: 96, height: 54) }

    private var pictureURL: URL? {
        if item.isAudio { return model.imageURL(item, .primary, height: 240) }
        return item.itemType == "Movie" ? model.imageURL(item, .backdrop, height: 240) : model.episodeThumbnailURL(item, height: 240)
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if isPlaying {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Colors.accent)
                } else {
                    Text("\(position)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            .frame(width: 30)

            AsyncArtwork(url: pictureURL, blurHash: nil, targetBlurHashSize: CGSize(width: 32, height: 18), contentMode: .fill) {
                Theme.Colors.surface.overlay(
                    Image(systemName: item.isAudio ? "music.note" : "film").foregroundStyle(Theme.Colors.textTertiary)
                )
            }
            .frame(width: pictureSize.width, height: pictureSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .bottom) {
                if let fraction = current.playbackFraction { ProgressBar(fraction: fraction).padding(4) }
            }
            .overlay {
                if isHovered {
                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(.white))
                            .shadow(color: .black.opacity(0.35), radius: 5)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Play the list from here")
                    .accessibilityLabel("Play the list from \(item.name)")
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 13.5, weight: isPlaying ? .semibold : .medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                let details = PlaylistText.details(of: item)
                if !details.isEmpty {
                    Text(details).font(.system(size: 12)).foregroundStyle(Theme.Colors.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if current.isWatched, !item.isAudio {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.Colors.textSecondary)
                    .accessibilityLabel("Watched")
            }
            if let duration = AudioDurationFormatter.trackClock(item.runTimeTicks) {
                Text(duration).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.Colors.textSecondary)
            }
            if isMovable {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .opacity(isHovered ? 1 : 0.45)
                    .help("Drag to change the order")
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isPlaying ? Theme.Colors.surfaceHover : (isHovered ? Theme.Colors.surface : .clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        // Not a `Button`: it would take the drag that moves the row.
        .onTapGesture(perform: activate)
        .help(item.isAudio ? "" : "Open the page of \(item.name)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, activate)
        .accessibilityAction(named: "Play", onPlay)
    }

    private func activate() {
        if item.isAudio { onPlay() } else { model.openPage(.movie(item.id)) }
    }
}
