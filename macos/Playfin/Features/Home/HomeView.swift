import SwiftUI
import AppKit

/// PlxNative-style home: a large visual that changes by itself, then horizontal rows
/// (Continue watching, then "Recently added" for each library).
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.pageMargins) private var margins

    var body: some View {
        Group {
            if model.heroMovies.isEmpty && !model.isChoosingFeatured {
                ErrorStateView(
                    title: model.isServerUnreachable ? tr("No saved content") : tr("Nothing to show yet"),
                    message: EmptyStateText.message(
                        isOffline: model.isServerUnreachable,
                        offline: tr("The server is unreachable. Downloaded items remain available in Downloads."),
                        online: tr("Add movies or series to your Jellyfin library, then refresh.")),
                    systemImage: model.isServerUnreachable ? "wifi.slash" : "film",
                    retry: { Task { await model.retryConnection() } })
            } else {
                ScrollView {
                    // Not lazy (a few rows of at most ~20 cards): the prefetch of a LazyVStack never settled
                    // here during playback and froze the app (two `sample`s of the frozen app).
                    VStack(alignment: .leading, spacing: 28) {
                        if model.heroMovies.isEmpty {
                            // The first titles of the banner are on their way: their place is kept.
                            Color.clear.containerRelativeFrame(.vertical) { height, _ in HeroBanner.height(in: height) }
                        } else {
                            HeroBanner(movies: model.heroMovies)
                        }

                        rows
                            // The banner runs under the sidebar; the rows stay beside it.
                            .padding(.leading, margins.leading)
                    }
                    .padding(.bottom, 48)
                    .musicMiniBarBottomClearance()
                }
                // Full-bleed edge-to-edge under the floating Liquid Glass navigation pill.
                .ignoresSafeArea(edges: [.top, .leading, .trailing])
            }
        }
        .background(Theme.Colors.background)
        // Banner titles: the current choice at once, then a new one every 30 minutes while the app is active.
        .task(id: scenePhase == .active) {
            await model.loadFeatured()
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                // No titles picked yet (server not reachable at launch): another try soon. Otherwise at least a
                // minute between two tries (offline, the choice cannot be renewed).
                let delay = model.featured.isEmpty ? 15 : max(60, model.featuredTimeLeft + 1)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await model.loadFeatured()
            }
        }
    }

    /// The rows under the banner: Continue watching, then Recently added per library.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 28) {
            let toContinue = model.toContinue
            if !toContinue.isEmpty { continueRow(tr("Continue watching"), items: toContinue) }
            if model.latestByLibrary.isEmpty {
                if !model.latest.isEmpty { posterRow(tr("Recently added"), items: model.latest, opensSeries: true) }
            } else {
                ForEach(model.latestByLibrary, id: \.library.id) { row in
                    posterRow(tr("Recently added in \(row.library.name)"), items: row.items, opensSeries: true,
                              isMusicLibrary: row.library.collectionType?.lowercased() == "music")
                        .environment(\.folderSymbol, row.library.folderSymbol)
                }
            }
        }
    }

    private func continueRow(_ title: String, items: [Movie]) -> some View {
        Shelf(title: title, cardWidth: Theme.Layout.continueWidth) {
            ForEach(items, id: \.id) { movie in
                RouteLink(value: Route.movie(movie.id)) {
                    ShelfCard(base: Theme.Layout.continueWidth) { ContinueCard(movie: movie, width: $0) }
                }
                .buttonStyle(CardButtonStyle())
            }
        }
    }

    /// `opensSeries`: an episode or a season opens its series ("Recently added", see `Movie.seriesPageId`), and in a
    /// music library a song or an album opens its artist (see `Route.browse`).
    private func posterRow(_ title: String, items: [Movie], opensSeries: Bool = false, isMusicLibrary: Bool = false) -> some View {
        let ratio = Movie.commonCardAspectRatio(of: items)
        return Shelf(title: title, cardWidth: Theme.Layout.posterWidth) {
            ForEach(items, id: \.id) { movie in
                RouteLink(value: opensSeries ? Route.browse(movie, inMusicLibrary: isMusicLibrary) : Route.movie(movie.id)) {
                    ShelfCard(base: Theme.Layout.posterWidth) {
                        PosterCard(movie: movie, imageHeight: 600, aspectRatio: ratio).frame(width: $0)
                    }
                }
                .buttonStyle(CardButtonStyle())
            }
        }
    }
}

/// A row that scrolls horizontally, with an optional title and arrows. A mouse wheel makes it
/// scroll sideways.
struct Shelf<Content: View>: View {
    var title: String?
    /// Shown after the title, which then opens the whole list.
    var count: String?
    var open: (() -> Void)?
    var horizontalPadding: CGFloat = Theme.Spacing.screenMargin
    var titleColor: Color = .primary
    /// Lazy only for cards of a fixed size (episodes: a season can hold hundreds). A lazy row takes the
    /// height of the cards it has loaded: with cards of different heights (posters 2:3, albums 1:1…), its
    /// prefetch changed the row height on every pass, the home was laid out again in an endless loop
    /// and the app froze.
    var isLazy = false
    /// Usual width of the cards. Given: the cards are resized a little so that a whole number of them fills the row
    /// (none cut by the window edge), and the arrows move by whole pages of cards. The cards read their width with
    /// `ShelfCard`.
    var cardWidth: CGFloat?
    /// Card to show first when the row appears (e.g. the episode to watch), with the distance from one card to
    /// the next and the number of cards. The row opens scrolled to it instead of on the first card.
    var startCard: (index: Int, stride: CGFloat, count: Int)?
    @ViewBuilder let content: Content
    @StateObject private var scroller = ShelfScroller()
    @State private var rowWidth: CGFloat = 0
    @Environment(\.isPageVisible) private var isPageVisible

    /// Space between two cards.
    static var spacing: CGFloat { 18 }

    private var fit: ShelfFit? {
        cardWidth.map { ShelfFit(base: $0, available: rowWidth - 2 * horizontalPadding, spacing: Self.spacing) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Without a title, the arrows keep their own line: a row that overflows can always be browsed.
            if title != nil || scroller.canScrollBack || scroller.canScrollForward {
                HStack {
                    if let title, let open {
                        Button(action: open) {
                            HStack(spacing: 8) {
                                SearchHeader(title: title, count: count)
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.Colors.textTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show all")
                    } else if let title {
                        Text(title).font(Theme.Typography.section).foregroundStyle(titleColor).lineLimit(1)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        arrowButton(systemName: "chevron.left", enabled: scroller.canScrollBack, help: tr("Previous")) {
                            scroller.scroll(by: -1)
                        }
                        arrowButton(systemName: "chevron.right", enabled: scroller.canScrollForward, help: tr("Next")) {
                            scroller.scroll(by: 1)
                        }
                    }
                    .opacity(scroller.canScrollBack || scroller.canScrollForward ? 1 : 0)
                }
                .padding(.horizontal, horizontalPadding)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if isLazy {
                        LazyHStack(alignment: .top, spacing: Self.spacing) { content }
                    } else {
                        HStack(alignment: .top, spacing: Self.spacing) { content }
                    }
                }
                .environment(\.shelfCardWidth, fit?.cardWidth)
                .coordinateSpace(name: ShelfCardPlace.space)
                .padding(.horizontal, horizontalPadding)
                // Room for the hover zoom, otherwise the row clips it.
                .padding(.vertical, 10)
                .background(ScrollViewFinder(scroller: scroller))
            }
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { rowWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, width in rowWidth = width }
        })
        .onChange(of: fit, initial: true) { _, fit in scroller.page = fit.map { ($0.stride, $0.cardsPerRow) } }
        .onAppear {
            openOnStartCard()
        }
        // The copy on this Mac may be older than what the server then says: the place changes with it.
        .onChange(of: [startCard?.index, startCard?.count]) { _, _ in
            if scroller.isStillOpening { openOnStartCard() }
        }
        .onChange(of: isPageVisible, initial: true) { _, visible in scroller.isActive = visible }
    }

    private func openOnStartCard() {
        guard let startCard, startCard.index > 0 || scroller.canScrollBack else { return }
        let width = CGFloat(startCard.count) * startCard.stride - Self.spacing + 2 * horizontalPadding
        scroller.startAt(x: CGFloat(startCard.index) * startCard.stride, contentWidth: width)
    }

    private func arrowButton(systemName: String, enabled: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(titleColor)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(Theme.Colors.surface)
                        .overlay(Circle().strokeBorder(Theme.Colors.hairline, lineWidth: 0.7))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.28)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Scrolls a horizontal row by one "page" at a time and tells whether one can still go each way.
@MainActor
final class ShelfScroller: ObservableObject {
    @Published var canScrollBack = false
    @Published var canScrollForward = false
    private weak var scrollView: NSScrollView?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var wheelMonitor: Any?
    private var pendingTargetX: CGFloat?
    /// Position to open the row at (see `Shelf.startCard`), applied once the row's content is wide enough.
    private var startX: CGFloat?
    /// Width of the row once all its cards are there.
    private var fullWidth: CGFloat = .infinity
    private let openedAt = ContinuousClock.now
    private var isMovedByUser = false
    /// Just opened, and not moved yet. Later, the row stays where it is: marking an episode as watched must not move it.
    var isStillOpening: Bool { !isMovedByUser && ContinuousClock.now - openedAt < .seconds(5) }
    /// Fitted rows (see `Shelf.cardWidth`): distance from one card to the next and cards per page. The arrows then
    /// move by whole pages and stop on a card edge.
    var page: (stride: CGFloat, cards: Int)?
    /// False while the row's page is covered by another one: the wheel then goes to the page on top.
    var isActive = true

    func attach(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        self.scrollView = scrollView

        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.documentView?.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateState() }
        })
        if let document = scrollView.documentView {
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateState() }
            })
        }
        installWheelMonitor()
        updateState()
    }

    /// Mouse wheel over the row: it scrolls the row horizontally (a mouse has no
    /// horizontal scrolling). The trackpad keeps its native behaviour. At the ends, the page scrolls normally.
    private func installWheelMonitor() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isActive, let scrollView = self.scrollView, event.window === scrollView.window,
                      scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil)) else { return event }
                if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { self.isMovedByUser = true }
                guard let delta = ShelfWheel.horizontalDelta(
                        deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                        isPrecise: event.hasPreciseScrollingDeltas
                      )
                else { return event }
                let clip = scrollView.contentView
                let current = clip.bounds.origin.x
                let target = min(max(self.minX(of: scrollView), current + delta), self.maxX(of: scrollView))
                guard abs(target - current) > 0.5 else { return event } // at the end: the page scrolls
                self.pendingTargetX = nil
                self.startX = nil
                self.isMovedByUser = true
                clip.setBoundsOrigin(NSPoint(x: target, y: clip.bounds.origin.y))
                scrollView.reflectScrolledClipView(clip)
                return nil
            }
        }
    }

    /// Opens the row at `x` (from the first card), without animation.
    func startAt(x: CGFloat, contentWidth: CGFloat = .infinity) {
        startX = x
        fullWidth = contentWidth
        applyStartPosition()
        // In case the row never gets as wide as expected: it goes as far as it can.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated { self?.applyStartPosition(force: true) }
        }
    }

    /// The cards of a lazy row arrive over several passes: the start position waits until it can be reached.
    private func applyStartPosition(force: Bool = false) {
        guard let startX, let scrollView else { return }
        // A card near the end can never reach the left edge: the end of the row is then the place to wait for.
        let wanted = min(minX(of: scrollView) + startX, max(minX(of: scrollView), fullWidth - scrollView.contentView.bounds.width))
        guard force || maxX(of: scrollView) >= wanted - 1 else { return }
        let target = min(wanted, maxX(of: scrollView))
        self.startX = nil
        let clip = scrollView.contentView
        clip.setBoundsOrigin(NSPoint(x: target, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }

    func updateState() {
        guard let scrollView else { return }
        applyStartPosition()
        let x = scrollView.contentView.bounds.origin.x
        // Only write if the value changes: a @Published notifies SwiftUI even for the same value,
        // which would redraw the whole row on every frame of the scroll.
        let back = x > minX(of: scrollView) + 1
        let forward = x < maxX(of: scrollView) - 1
        if back != canScrollBack { canScrollBack = back }
        if forward != canScrollForward { canScrollForward = forward }
    }

    /// Leftmost position: negative when the sidebar covers the content (automatic margin),
    /// otherwise the first poster would stay hidden underneath.
    private func minX(of scrollView: NSScrollView) -> CGFloat {
        -scrollView.contentView.contentInsets.left
    }

    private func maxX(of scrollView: NSScrollView) -> CGFloat {
        let documentWidth = scrollView.documentView?.frame.width ?? 0
        return max(minX(of: scrollView), documentWidth - scrollView.contentView.bounds.width + scrollView.contentView.contentInsets.right)
    }

    /// `direction`: -1 towards the left, 1 towards the right. Moves by 80% of the visible width.
    /// Quick clicks add up: we start from the current destination, not from the position on screen.
    func scroll(by direction: CGFloat) {
        guard let scrollView else { return }
        startX = nil
        isMovedByUser = true
        let clip = scrollView.contentView
        let start = pendingTargetX ?? clip.bounds.origin.x
        let wanted = page.map { ShelfFit.pageTarget(from: start, direction: direction, stride: $0.stride, cards: $0.cards,
                                                     origin: minX(of: scrollView)) }
            ?? start + direction * clip.bounds.width * 0.8
        let target = min(max(minX(of: scrollView), wanted), maxX(of: scrollView))
        pendingTargetX = target
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            clip.animator().setBoundsOrigin(NSPoint(x: target, y: clip.bounds.origin.y))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.pendingTargetX == target { self?.pendingTargetX = nil }
            }
        })
        scrollView.reflectScrolledClipView(clip)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
    }
}

/// Card width of a fitted row (pure functions, tested): the whole number of cards closest to their usual width
/// fills the row exactly, so no card is cut by the window edge.
struct ShelfFit: Equatable {
    let cardsPerRow: Int
    let cardWidth: CGFloat
    let stride: CGFloat

    init(base: CGFloat, available: CGFloat, spacing: CGFloat) {
        let room = max(available, base)
        let count = max(1, Int(((room + spacing) / (base + spacing)).rounded()))
        cardsPerRow = count
        cardWidth = ((room - CGFloat(count - 1) * spacing) / CGFloat(count)).rounded(.down)
        stride = cardWidth + spacing
    }

    /// Next page: whole cards further, on a card edge (positions measured from `origin`, the first card).
    static func pageTarget(from x: CGFloat, direction: CGFloat, stride: CGFloat, cards: Int, origin: CGFloat) -> CGFloat {
        let index = ((x - origin) / stride).rounded() + direction * CGFloat(cards)
        return origin + max(0, index) * stride
    }
}

private struct ShelfCardWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// Width of the cards in a fitted `Shelf` (nil elsewhere).
    var shelfCardWidth: CGFloat? {
        get { self[ShelfCardWidthKey.self] }
        set { self[ShelfCardWidthKey.self] = newValue }
    }
}

/// A card of a fitted `Shelf`: gives the width chosen by the row (or the usual one before the row is measured).
///
/// The home holds a hundred cards and shows about fifteen: those on screen are built at once, the ones beside them a
/// moment later (after the page change), the others when the scroll comes near. A card stays once built.
struct ShelfCard<Content: View>: View {
    let base: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.shelfCardWidth) private var width
    @State private var isBuilt = false
    @State private var place = ShelfCardPlace.far

    var body: some View {
        if isBuilt {
            content(width ?? base)
        } else {
            // Its width only: the first card of the row, always built, gives the height.
            Color.clear
                .frame(width: width ?? base, height: 1)
                .onGeometryChange(for: ShelfCardPlace.self, of: { proxy in
                    ShelfCardPlace(
                        x: proxy.frame(in: .named(ShelfCardPlace.space)).minX,
                        row: proxy.bounds(of: .scrollView(axis: .horizontal)), page: proxy.bounds(of: .scrollView(axis: .vertical))
                    )
                }, action: {
                    place = $0
                    if $0 == .visible { isBuilt = true }
                })
                .task(id: place) {
                    // Not all in the same frame.
                    guard place == .near, (try? await Task.sleep(for: .milliseconds(.random(in: 400...900)))) != nil else { return }
                    isBuilt = true
                }
        }
    }
}

/// Where a card that is not built yet is, compared with the screen (pure function, tested).
enum ShelfCardPlace: Equatable {
    case visible, near, far

    static let space = "shelf"

    /// `x`: place in the row. `row` and `page`: what the row and the page show, seen from the card (nil without a scroll
    /// view: everything is shown).
    init(x: CGFloat, row: CGRect?, page: CGRect?) {
        let across = row.map { Self.distance(from: 0, to: $0.minX...$0.maxX) } ?? 0
        let down = page.map { Self.distance(from: 0, to: $0.minY...$0.maxY) } ?? 0
        if x < 1 || (across <= 0 && down <= 0) {
            self = .visible
        } else if across <= (row?.width ?? 0) * 0.5, down <= (page?.height ?? 0) * 0.5 {
            self = .near
        } else {
            self = .far
        }
    }

    /// 0 inside the range. A card starting before the range may still show: a card's width is let through.
    private static func distance(from point: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        max(0, max(range.lowerBound - 400 - point, point - range.upperBound))
    }
}

/// Conversion of the mouse wheel into horizontal scrolling of the rows (pure function, tested).
enum ShelfWheel {
    /// Points travelled per wheel notch.
    static let pointsPerLine: CGFloat = 60

    /// Horizontal offset to apply, or nil if the event must keep its normal effect
    /// (trackpad, or gesture already horizontal).
    static func horizontalDelta(deltaX: CGFloat, deltaY: CGFloat, isPrecise: Bool) -> CGFloat? {
        guard !isPrecise, deltaY != 0, abs(deltaY) > abs(deltaX) else { return nil }
        return -deltaY * pointsPerLine
    }
}

/// Finds the `NSScrollView` that contains the row, so it can be scrolled with the arrows.
private struct ScrollViewFinder: NSViewRepresentable {
    let scroller: ShelfScroller

    func makeNSView(context: Context) -> NSView { FinderView(scroller: scroller) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class FinderView: NSView {
        let scroller: ShelfScroller
        init(scroller: ShelfScroller) {
            self.scroller = scroller
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let scrollView = self.enclosingScrollView else { return }
                MainActor.assumeIsolated { self.scroller.attach(scrollView) }
            }
        }
    }
}

/// Large visual at the top of the home (PlxNative style): full-bleed background, title logo, gradients to the
/// app background. Changes every 15 seconds, except on hover, with the window inactive or the home covered (player, page).
struct HeroBanner: View {
    @Environment(AppModel.self) private var model
    let movies: [Movie]
    @State private var index = 0
    @State private var isHovered = false
    @Environment(\.isPageVisible) private var isPageVisible
    @Environment(\.pageMargins) private var margins

    private func backdropURL(_ movie: Movie) -> URL? { model.imageURL(movie, .backdrop, height: 1440) }
    @Environment(\.scenePhase) private var scenePhase

    /// About 56 % of the window, never under 380 pt: balanced Apple TV hero with Continue watching clearly framed below.
    static func height(in windowHeight: CGFloat) -> CGFloat { max(380, windowHeight * 0.56) }

    private var current: Movie { movies[min(index, movies.count - 1)] }
    private var movieIds: [String] { movies.map(\.id) }

    /// Next (1) or previous (-1) title, going round.
    private func step(by offset: Int) {
        guard movies.count > 1 else { return }
        withAnimation(Theme.Motion.hero) { index = (index + offset + movies.count) % movies.count }
    }

    private func heroArrow(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 44, height: 88)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    var body: some View {
        let movie = current
        Color.clear
            // Height proportional to the window (see `height(in:)`): full screen = cinematic visual
            .containerRelativeFrame(.vertical) { height, _ in Self.height(in: height) }
            .frame(maxWidth: .infinity)
            .overlay {
                AsyncArtwork(
                    url: backdropURL(movie),
                    blurHash: movie.backdropBlurHash,
                    targetBlurHashSize: CGSize(width: 64, height: 36),
                    content: { image in
                        // Fills the banner, aligned on its top edge: what is cropped is the bottom, under the
                        // gradient and the text (centred across when the window is narrow).
                        image.resizable().scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                    },
                    placeholder: { Theme.Colors.background }
                )
                .id(movie.id)
                .transition(.opacity)
            }
            .clipped()
            // Clean bottom-only fade into the page background: keeps the top, left, center and right
            // of the backdrop bright and vivid while blending smoothly into the shelves below.
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.48),
                        .init(color: Theme.Colors.background.opacity(0.68), location: 0.80),
                        .init(color: Theme.Colors.background, location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    MovieLogoOrTitle(movie: movie, logoOwnerIsSeries: true, maxLogoHeight: 110, titleFont: Theme.Typography.hero)
                        .frame(maxWidth: 520, alignment: .leading)
                    if let subtitle = movie.episodeSubtitle {
                        Text(subtitle)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                    Text(heroMetadataLine(for: movie))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                    HStack(spacing: 12) {
                        PlayButton(title: movie.resumeSeconds > 0 ? tr("Resume") : tr("Play")) {
                            model.play(movie, fromStart: false)
                        }
                        RouteLink(value: Route.movie(movie.id)) {
                            Image(systemName: "info")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .frame(width: 39, height: 39)
                                .background(CinemaGlassCircle(borderOpacity: 0.28))
                                .contentShape(Circle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .help("Details")
                        .accessibilityLabel("Details")
                    }
                    .padding(.top, 8)
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.leading, margins.leading)
                .padding(.bottom, 32)
                .id(movie.id)
                .transition(.opacity)
            }
            .overlay(alignment: .bottomTrailing) {
                if movies.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(movies.indices, id: \.self) { i in
                            Button {
                                withAnimation(Theme.Motion.hero) { index = i }
                            } label: {
                                Capsule()
                                    .fill(i == index ? Theme.Colors.accent : Theme.Colors.textTertiary)
                                    .frame(width: i == index ? 18 : 7, height: 7)
                                    .frame(width: 24, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Item \(i + 1) of \(movies.count)")
                        }
                    }
                    .animation(Theme.Motion.standard, value: index)
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.bottom, 32)
                }
            }
            // Previous / next title, like the Apple TV app: arrows on the sides (shown under the pointer)…
            .overlay {
                if movies.count > 1 {
                    HStack {
                        heroArrow("chevron.left", help: tr("Previous")) { step(by: -1) }
                        Spacer()
                        heroArrow("chevron.right", help: tr("Next")) { step(by: 1) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.leading, margins.leading)
                    .opacity(isHovered ? 1 : 0)
                    .animation(Theme.Motion.hover, value: isHovered)
                }
            }
            // …and a two-finger swipe over the banner (not over the sidebar, which covers its left part).
            .background(
                HorizontalSwipeReader(isActive: isPageVisible && movies.count > 1) { step(by: $0) }
                    .padding(.leading, margins.leading)
            )
            .onHover { isHovered = $0 }
            // New titles (every 30 minutes): from the first one.
            .onChange(of: movieIds) { _, _ in index = 0 }
            // Preloads the next image: the fade goes to the real image, not to a BlurHash then the image.
            .task(id: index) {
                guard movies.count > 1 else { return }
                let next = movies[(index + 1) % movies.count]
                if let url = backdropURL(next) {
                    _ = try? await ImageCache.shared.loadImage(forKey: ImageCache.shared.cacheKey(for: url), from: url)
                }
            }
            // No rotation (neither decoding nor fade) if the home is covered (opened page), during playback or with
            // the window inactive: the loop only runs while all hold, and restarts when they change (an environment
            // value read inside a running task would stay at its value of the start).
            .task(id: isPageVisible && scenePhase == .active && model.playback == nil) {
                guard isPageVisible, scenePhase == .active, model.playback == nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, !isHovered, movies.count > 1 else { continue }
                    withAnimation(Theme.Motion.hero) { index = (index + 1) % movies.count }
                }
            }
    }

    /// Clean understated hero metadata: year · duration · resolution (no container or star noise).
    private func heroMetadataLine(for movie: Movie) -> String {
        let parts = [
            movie.productionYear.map(String.init),
            movie.formattedDuration,
            movie.resolutionBadge
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? movie.infoLine : parts.joined(separator: " · ")
    }
}

/// 16:9 "Continue watching" card: thumbnail, progress, remaining time.
struct ContinueCard: View {
    @Environment(AppModel.self) private var model
    let movie: Movie
    var width: CGFloat = Theme.Layout.continueWidth
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                AsyncArtwork(
                    url: movie.itemType == "Episode"
                        ? model.episodeThumbnailURL(movie, height: 540)
                        : model.imageURL(movie, .backdrop, height: 540),
                    blurHash: movie.backdropBlurHash,
                    targetBlurHashSize: CGSize(width: 48, height: 27),
                    contentMode: .fill
                )
                .frame(width: width, height: width * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(
                            isHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline,
                            lineWidth: isHovered ? 1.5 : 0.6
                        )
                )
            }
            .opacity(model.isServerUnreachable && !model.downloads.downloadedIds.contains(movie.id) ? 0.5 : 1.0)
            .overlay(alignment: .bottomTrailing) {
                if isHovered {
                    PlayOverlayButton(item: movie, size: 36)
                        .padding(12)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = movie.playbackFraction {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.6)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 30)
                        ProgressBar(fraction: fraction)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) { DownloadedBadge(itemId: movie.id).padding(8) }
            .scaleEffect(isHovered ? 1.025 : 1)
            .animation(Theme.Motion.hover, value: isHovered)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                if let episode = movie.episodeSubtitle {
                    Text(episode)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            // The next episode of a series has not been started.
            if movie.resumeSeconds > 0 {
                Button("Resume playback", systemImage: "play.fill") { model.play(movie, fromStart: false) }
                Button("Play from the beginning", systemImage: "arrow.counterclockwise") { model.play(movie, fromStart: true) }
            } else {
                Button("Play", systemImage: "play.fill") { model.play(movie, fromStart: false) }
            }
            Divider()
            WatchedMenuItems(movie: movie)
            AddToListMenuItem(movie: movie)
            Divider()
            RouteLink(tr("Details"), value: Route.movie(movie.id))
        }
    }
}

/// What a trackpad gesture turned out to be (see `HorizontalSwipeReader`).
private enum SwipeDecision { case undecided, horizontal, vertical }

/// A two-finger horizontal swipe over this view: `onSwipe(1)` towards the next item (fingers to the left), `-1`
/// towards the previous one. One step per gesture; vertical gestures keep scrolling the page.
struct HorizontalSwipeReader: NSViewRepresentable {
    let isActive: Bool
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak coordinator] event in
            let used = MainActor.assumeIsolated { coordinator?.handle(event) ?? false }
            return used ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onSwipe = onSwipe
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var monitor: Any?
        var isActive = false
        var onSwipe: (Int) -> Void = { _ in }
        /// Movement of the current gesture, until it is clearly horizontal (or vertical).
        private var travel = CGSize.zero
        private var decision = SwipeDecision.undecided

        /// True when the event belongs to a horizontal swipe over the view (it then goes no further).
        func handle(_ event: NSEvent) -> Bool {
            if event.phase == .began {
                travel = .zero
                decision = .undecided
            }
            // Only the fingers on the trackpad (not the momentum after them, nor a mouse wheel).
            guard isActive, event.phase == .began || event.phase == .changed,
                  let view, let window = view.window, event.window === window, !view.isHiddenOrHasHiddenAncestor,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil))
            else { return decision == .horizontal && event.momentumPhase != [] }

            switch decision {
            case .vertical:
                return false
            case .horizontal:
                return true
            case .undecided:
                travel.width += event.scrollingDeltaX
                travel.height += event.scrollingDeltaY
                guard abs(travel.width) + abs(travel.height) > 12 else { return false }
                guard abs(travel.width) > abs(travel.height) * 1.5 else {
                    decision = .vertical
                    return false
                }
                decision = .horizontal
                // Content moving right (fingers to the right): the previous item.
                onSwipe(travel.width > 0 ? -1 : 1)
                return true
            }
        }
    }
}
