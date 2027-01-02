import SwiftUI

/// The pages one can navigate deeper into from a section.
enum Route: Hashable {
    case movie(String)
    /// Everything a person acts in (or directed), across the user's libraries.
    case person(id: String, name: String)
    /// The artist of a song or album (search results): their page rather than the song's or album's.
    case artist(ofItem: String)
    /// The episodes of a series that are on this Mac (Downloads screen).
    case downloadedSeries(id: String, name: String)
    /// A title that the library does not have, found by the request server.
    case requestable(id: Int64, kind: RequestKind, name: String)

    /// Page of a card in a "Recently added" row: a song or an album of a music library opens its artist,
    /// an episode or a season its series, anything else its own page.
    static func browse(_ item: Movie, inMusicLibrary: Bool) -> Route {
        if inMusicLibrary && item.opensArtistPage { return .artist(ofItem: item.id) }
        return .movie(item.seriesPageId)
    }
}

extension Movie {
    /// A song or an album: opened from a list, it shows its artist (see `Route.artist`).
    var opensArtistPage: Bool {
        isMusicTrack || itemType?.caseInsensitiveCompare("MusicAlbum") == .orderedSame
    }
}

/// Chromeless Cinema Pure main view: full-bleed page stack topped by a floating Liquid Glass navigation pill.
struct LibraryView: View {
    @Environment(AppModel.self) private var model

    /// Pages opened over the first page of the visible section, the last one on top (see `OpenedPage`).
    @State private var pages: [OpenedPage] = []
    /// Section on screen. It follows `model.selectedSection` with a fade.
    @State private var displayedSection: AppModel.SidebarSection?
    /// Pages fading in. Meanwhile the one under stays drawn: the two cross-fade.
    @State private var openingPages = 0
    /// Suggestions replaced by the next one, closed once they are hidden.
    @State private var replacedPages: Set<UUID> = []
    @State private var swipe = SwipeBack()
    /// Key of the first page of the section for `SwipeBack` (the opened pages have their own).
    @State private var rootPageID = UUID()
    @Environment(\.scenePhase) private var scenePhase
    /// The window is in full screen (see `FullScreenReader`).
    @State private var isFullScreen = false

    private var section: AppModel.SidebarSection { displayedSection ?? model.selectedSection }
    private var showsMusicMiniBar: Bool { model.musicPlayback != nil && !model.isMusicPlayerExpanded }

    var body: some View {
        ZStack(alignment: .top) {
            // Another section: another stack, which fades in over the old one.
            pageStack
                .id(section)
                .transition(.opacity)

            // Native macOS titlebar drag + double-click-to-zoom strip.
            // On opened detail pages, leave `PageBackButton` (leading 86..120) uncovered so back clicks always pass through.
            if !isFullScreen {
                WindowTitlebarInteractionArea()
                    .frame(height: 56)
                    .padding(.leading, pages.isEmpty ? 0 : 132)
                    .ignoresSafeArea(edges: .top)
                    .zIndex(5)
            }

            // Floating Liquid Glass navigation bar aligned with the macOS traffic lights at the top edge.
            if pages.isEmpty {
                ZStack(alignment: .top) {
                    // Subtle top veil only on scrolled grids (never darkening the Home hero banner).
                    if section != .home {
                        LinearGradient(
                            colors: [Theme.Colors.background.opacity(0.75), Theme.Colors.background.opacity(0.25), .clear],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 82)
                        .allowsHitTesting(false)
                    }

                    VStack(spacing: 10) {
                        FloatingNavBar(activeSection: section)
                            .environment(\.isWindowFullScreen, isFullScreen)

                        if model.isServerUnreachable {
                            OfflineBanner()
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
                .ignoresSafeArea(edges: .top)
                .transition(.opacity)
                .zIndex(10)
            } else if model.isServerUnreachable {
                OfflineBanner()
                    .padding(.top, 56)
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .modifier(HiddenToolbarTitle(title: title))
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar(isFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .onAppear { displayedSection = model.selectedSection }
        // The new section opens on its first page, with a fade.
        .onChange(of: model.selectedSection) { _, newSection in
            guard newSection != displayedSection else { return }
            withAnimation(Theme.Motion.page) {
                displayedSection = newSection
                pages = []
            }
        }
        // A click on the section already shown: back to its first page.
        .onChange(of: model.sectionRootRequests) { _, _ in
            guard model.selectedSection == section, !pages.isEmpty else { return }
            withAnimation(Theme.Motion.page) { pages = [] }
        }
        .onChange(of: model.goBackRequests) { _, _ in
            _ = goBack()
        }
        .onChange(of: model.closeRequests) { _, _ in
            if let route = model.routeToClose { close(route) }
        }
        .onDeletion { ids in closePages { $0.isOf(anyOf: ids) } }
        .onAppear { model.openPendingItem() }
        .onChange(of: model.openRequests) { _, _ in
            if let route = model.requestedRoute { open(route, isSuggestion: model.isRequestedFromSuggestion) }
        }
        .animation(Theme.Motion.standard, value: model.isServerUnreachable)
        .animation(Theme.Motion.page, value: pages.isEmpty)
        .overlay(alignment: .bottom) {
            if showsMusicMiniBar {
                MusicMiniBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.standard, value: model.musicPlayback?.movie.id != nil)
        .animation(Theme.Motion.page, value: model.isMusicPlayerExpanded)
        // A single OLED black background for all screens: nothing changes tint while navigating.
        .background(Theme.Colors.background.ignoresSafeArea())
        .background(WindowChromeConfigurator(appearance: model.appTheme.nsAppearance))
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.offlineAlertMessage != nil },
                set: { if !$0 { model.offlineAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.offlineAlertMessage ?? "")
        }
        .background(FullScreenReader(isFullScreen: $isFullScreen))
        // Escape, two-finger swipe, mouse back button: back to the previous page.
        .background(GoBackMonitor(
            canGoBack: { canGoBack },
            goBack: { goBack() },
            swipeBegan: { swipeBegan() },
            swipeMoved: { swipe.move(to: $0) },
            swipeEnded: { swipeEnded(goingBack: $0) }
        ))
    }

    /// The first page of the section, then the opened pages over it. Only the top one is shown and can be used;
    /// the one under it shows while a page fades in (`openingPages`) and during a swipe.
    private var pageStack: some View {
        GeometryReader { safe in
            let safeFrame = safe.frame(in: .global)
            GeometryReader { full in
                let margins = Self.margins(of: safeFrame, in: full.frame(in: .global), sidebarOverPage: true)
                ZStack {
                    page(id: rootPageID, depth: 0, margins: margins) { rootView }
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        self.page(id: page.id, depth: index + 1, margins: margins) { routeContent(for: page.route) }
                            .transition(.opacity)
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    /// Margins between the area pages may use (`safe`) and the whole column (`full`).
    /// `sidebarOverPage`: no leading margin for any sidebar, which then shows over the page.
    static func margins(of safe: CGRect, in full: CGRect, sidebarOverPage: Bool = false) -> EdgeInsets {
        EdgeInsets(
            top: max(0, safe.minY - full.minY),
            leading: sidebarOverPage ? 0 : max(0, safe.minX - full.minX),
            bottom: max(0, full.maxY - safe.maxY),
            trailing: max(0, full.maxX - safe.maxX)
        )
    }

    private func page(id: UUID, depth: Int, margins: EdgeInsets, @ViewBuilder content: () -> some View) -> some View {
        let isTop = depth == pages.count
        let isBelow = depth == pages.count - 1
        let isShown = isTop || (isBelow && (openingPages > 0 || swipe.isActive))
        return PageHost(
            id: id,
            isShown: isShown,
            swipe: swipe,
            content: content()
                // An opened page has its floating Liquid Glass Back button at the top left.
                .overlay(alignment: .topLeading) {
                    if depth > 0 { PageBackButton() }
                }
                // Opaque: nothing of the page below shows through.
                .background(Theme.Colors.background.ignoresSafeArea())
                // The page is in its own view: what it reads from its surroundings is passed here.
                .environment(model)
                .environment(\.isPageVisible, isTop)
                .environment(\.pageMargins, margins)
                .environment(\.musicMiniBarInset, showsMusicMiniBar ? MusicMiniBar.scrollBottomClearance : 0)
                .environment(\.isWindowFullScreen, isFullScreen)
                .environment(\.hasWindowControlsOverPage, !isFullScreen)
                .environment(\.scenePhase, scenePhase)
                .tint(Theme.Colors.accent)
        )
        // Only the fades are animated, never the page's size.
        .transaction { $0.animation = nil }
        .allowsHitTesting(isTop && !swipe.isActive)
        .accessibilityHidden(!isTop)
    }

    @ViewBuilder
    private var rootView: some View {
        switch section {
        case .home: HomeView()
        case .movies: MoviesGridView()
        case .library(let libId): LibraryGridView(libraryId: libId)
        case .search: SearchView()
        case .favorites: FavoritesView()
        case .downloads: DownloadsView()
        }
    }

    private var title: String {
        if let page = pages.last {
            switch page.route {
            case .movie(let id): return model.movie(id: id)?.name ?? ""
            case .person(_, let name), .downloadedSeries(_, let name), .requestable(_, _, let name): return name
            case .artist: return ""
            }
        }
        switch section {
        case .home: return tr("Home")
        case .movies: return tr("Movies")
        case .library(let libId): return model.libraries.first(where: { $0.id == libId })?.name ?? tr("Library")
        case .search: return tr("Search")
        case .favorites: return tr("Favourites")
        case .downloads: return tr("Downloads")
        }
    }

    /// True when the visible section has a page to close.
    private var canGoBack: Bool {
        !pages.isEmpty && !swipe.isActive
    }

    /// Opens a page over the current one: it fades in, the current one staying drawn under it meanwhile.
    /// From one suggestion ("More like this") to the next, the new page takes the place of the current one: "Back" then
    /// leads to the title one started from, however many suggestions were looked at.
    private func open(_ route: Route, isSuggestion: Bool = false) {
        guard !swipe.isActive else { return }
        if let replaced = OpenedPage.replacedPage(in: pages, bySuggestion: isSuggestion) { replacedPages.insert(replaced) }
        openingPages += 1
        withAnimation(Theme.Motion.page) {
            pages.append(OpenedPage(route: route, isSuggestion: isSuggestion))
        } completion: {
            openingPages -= 1
            // Another page may have been opened during this fade: its own end does it.
            if openingPages == 0 { closeReplacedPages() }
        }
    }

    private func closeReplacedPages() {
        guard !replacedPages.isEmpty else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pages = OpenedPage.closing(replacedPages, in: pages) }
        replacedPages = []
    }

    /// Closes the current page: it fades out over the previous one. False when there is nothing to close.
    private func goBack() -> Bool {
        guard canGoBack else { return false }
        withAnimation(Theme.Motion.page) { _ = pages.popLast() }
        return true
    }

    /// Closes the page of a route.
    private func close(_ route: Route) { closePages { $0.route == route } }

    /// On top, like "Back"; under others, a page is simply no longer there when one comes back.
    private func closePages(where isClosed: (OpenedPage) -> Bool) {
        guard !swipe.isActive, let top = pages.last else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pages.removeAll { $0.id != top.id && isClosed($0) } }
        if isClosed(top) { _ = goBack() }
    }

    private func swipeBegan() {
        // Before the end of the fade, the swipe would uncover the page being replaced.
        closeReplacedPages()
        guard let top = pages.last else { return }
        let below = pages.count >= 2 ? pages[pages.count - 2].id : rootPageID
        swipe.begin(top: top.id, below: below)
    }

    /// `goingBack`: the page has left on the right, the previous one is already in its place.
    private func swipeEnded(goingBack: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if goingBack { _ = pages.popLast() }
            swipe.finish(pageClosed: goingBack)
        }
    }

    @ViewBuilder
    private func routeContent(for route: Route) -> some View {
        switch route {
        case .movie(let id):
            ItemLoaderView(id: id)
        case .person(let id, let name):
            PersonView(personId: id, name: name)
        case .artist(let itemId):
            ArtistPageLoaderView(itemId: itemId)
        case .downloadedSeries(let id, let name):
            DownloadedSeriesView(id: id, name: name)
        case .requestable(let id, let kind, let name):
            RequestableTitleView(id: id, kind: kind, name: name)
        }
    }
}

/// The window keeps its title (Window menu, Mission Control), but the toolbar does not show it.
private struct HiddenToolbarTitle: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.navigationTitle(title).toolbar(removing: .title)
        } else {
            content.navigationTitle("")
        }
    }
}

/// Follows whether the window of this view is in full screen.
private struct FullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            let center = NotificationCenter.default
            coordinator.observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak coordinator] note in
                MainActor.assumeIsolated {
                    guard let coordinator, let window = note.object as? NSWindow, window === coordinator.view?.window else { return }
                    coordinator.isFullScreen.wrappedValue = name == NSWindow.didEnterFullScreenNotification
                }
            })
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isFullScreen = $isFullScreen
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
    }

    func makeCoordinator() -> Coordinator { Coordinator(isFullScreen: $isFullScreen) }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var isFullScreen: Binding<Bool>
        var observers: [NSObjectProtocol] = []

        init(isFullScreen: Binding<Bool>) {
            self.isFullScreen = isFullScreen
        }
    }
}

/// Ensures the macOS window uses a completely transparent title bar and OLED black backing color
/// so content extends seamlessly behind the traffic lights with zero titlebar band.
private struct WindowChromeConfigurator: NSViewRepresentable {
    var appearance: NSAppearance?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated {
                guard let window = view?.window else { return }
                configure(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { configure(window) }
    }

    @MainActor
    private func configure(_ window: NSWindow) {
        window.appearance = appearance
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.backgroundColor = Theme.Colors.backgroundNS
        window.toolbar = nil
    }
}

/// Invisible top-edge hit zone restoring standard macOS titlebar window dragging and double-click-to-zoom
/// (or minimize, following System Settings › Desktop & Dock › Double-click a window's title bar) when the
/// app runs with `.windowStyle(.hiddenTitleBar)` and `window.toolbar = nil`.
private struct WindowTitlebarInteractionArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitlebarDragView { TitlebarDragView() }
    func updateNSView(_ nsView: TitlebarDragView, context: Context) {}

    final class TitlebarDragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                switch action {
                case "Minimize":
                    window.miniaturize(nil)
                case "None":
                    break
                default:
                    window.zoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }
}

/// Loads the record of an item that is not in memory yet, then shows the right page.
struct ItemLoaderView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var failed = false

    var body: some View {
        Group {
            if let movie = model.movie(id: id) {
                if movie.isSeries {
                    SeriesDetailView(series: movie)
                } else if movie.isMusicArtist {
                    MusicArtistDetailView(artist: movie)
                } else if movie.isPlaylist {
                    PlaylistDetailView(playlist: movie)
                } else if movie.isMusicAlbum {
                    MusicAlbumDetailView(album: movie)
                } else if movie.isAudio {
                    AudioBookDetailView(item: movie)
                } else if movie.isContainer {
                    FolderDetailView(folder: movie)
                } else {
                    MovieDetailView(movie: movie)
                }
            } else if failed {
                ErrorStateView(
                    title: tr("Item not found"),
                    message: tr("This item is no longer available, or the server is not responding."),
                    systemImage: "questionmark.folder",
                    retry: { failed = false; Task { await load() } }
                )
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await load() }
    }

    private func load() async {
        // Downloaded by itself or with its season: never shown before, and the server may not answer.
        if model.movie(id: id) == nil, let item = model.downloads.downloadedItem(id) { model.remember([item]) }
        await model.loadDetails(of: id)
        if model.movie(id: id) == nil { failed = true }
    }
}

/// Finds the artist of a song or album, then shows their page (the item's own page if the server has none).
struct ArtistPageLoaderView: View {
    @Environment(AppModel.self) private var model
    let itemId: String
    @State private var pageId: String?

    var body: some View {
        Group {
            if let pageId {
                ItemLoaderView(id: pageId)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            pageId = await model.artistPageId(ofItem: itemId) ?? itemId
        }
        // The artist stays when the song or the album that led here goes away. Without an artist, this is the page of that item.
        .onDeletion { ids in if let pageId, ids.contains(pageId) { model.closePage(.artist(ofItem: itemId)) } }
    }
}

extension EnvironmentValues {
    /// False when another page is opened over this one: a covered page stays alive (scroll position…, see
    /// `OpenedPage`), so its periodic work must pause by itself.
    @Entry var isPageVisible = true
    /// Margins of the pages (top of the window): for full-bleed pages whose content breathes under controls.
    @Entry var pageMargins = EdgeInsets()
    @Entry var hasWindowControlsOverPage = false
    /// The main window is in full screen (its toolbar and window buttons are hidden, see `LibraryView`).
    @Entry var isWindowFullScreen = false
    /// Bottom scroll clearance needed while the floating `MusicMiniBar` is docked at the bottom edge.
    @Entry var musicMiniBarInset: CGFloat = 0
}
