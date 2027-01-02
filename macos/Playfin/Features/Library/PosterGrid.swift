import AppKit
import SwiftUI

/// Every grid of posters of the app: libraries (in one grid or under a header per letter), favourites, search results,
/// people, folders. It goes in a vertical `ScrollView`, alone or among other views.
///
/// Not a `LazyVGrid`: it guesses the place of the rows it has not shown yet, and corrects itself when they come in. The
/// view then jumped up or down in the middle of a scroll. Every card has the same known size here, so each one has its
/// exact place from the start (`PosterGridLayout`), and only those near the screen exist.
struct PosterGrid: View {
    @Environment(AppModel.self) private var model
    private let items: [Movie]
    /// Header of each group of cards, with their number: they follow one another in `items`.
    private let letters: [(letter: String, count: Int)]?
    private let columnRange: (min: CGFloat, max: CGFloat)
    private let aspectRatio: Double
    private let imageHeight: UInt32
    private let isCentered: Bool
    private let scroller: PosterGridScroller?
    private let route: (Movie) -> Route
    private let subtitle: ((Movie) -> String)?

    /// A library.
    init(content: GridContent, showsLetterSections: Bool, cardSize: CardSize, scroller: PosterGridScroller) {
        items = showsLetterSections ? content.sectioned : content.filtered
        letters = showsLetterSections ? content.sections.map { ($0.letter, $0.movies.count) } : nil
        columnRange = cardSize.columnRange
        aspectRatio = content.cardAspectRatio
        imageHeight = cardSize.imageHeight
        isCentered = !showsLetterSections
        self.scroller = scroller
        route = { .movie($0.id) }
        subtitle = nil
    }

    /// Any other list. The cards all take the most common shape among them.
    init(items: [Movie], columnRange: (min: CGFloat, max: CGFloat) = (Theme.Layout.posterWidth, Theme.Layout.posterWidth),
         route: @escaping (Movie) -> Route = { .movie($0.id) }, subtitle: ((Movie) -> String)? = nil) {
        self.items = items
        letters = nil
        self.columnRange = columnRange
        aspectRatio = Movie.commonCardAspectRatio(of: items)
        imageHeight = 600
        isCentered = false
        scroller = nil
        self.route = route
        self.subtitle = subtitle
    }

    @State private var width: CGFloat = 0
    /// The cards that exist, by their place in `items`.
    @State private var mounted: Range<Int> = 0..<0
    @State private var preloader = PosterPreloader()

    var body: some View {
        let layout = PosterGridLayout(
            width: width, columnRange: columnRange, cardAspectRatio: aspectRatio,
            captionHeight: PosterCard.captionHeight + (subtitle == nil ? 0 : PosterCard.subtitleHeight), headerHeight: LetterSectionHeader.height,
            itemCount: items.count, sections: letters?.map(\.count), isCentered: isCentered
        )
        let cells = mounted.clamped(to: items.indices).map { Cell(index: $0, movie: items[$0]) }
        ExactPlacement(height: layout.height) {
            ForEach(cells) { cell in
                RouteLink(value: route(cell.movie)) {
                    PosterCard(movie: cell.movie, imageHeight: imageHeight, aspectRatio: aspectRatio, subtitle: subtitle?(cell.movie))
                }
                .buttonStyle(CardButtonStyle())
                .layoutValue(key: PlacementKey.self, value: layout.frame(ofItem: cell.index))
            }
            if let letters, width > 0 {
                ForEach(Array(letters.enumerated()), id: \.element.letter) { index, section in
                    let frame = layout.headerFrame(ofSection: index)
                    let travel = layout.headerTravel(ofSection: index)
                    LetterSectionHeader(letter: section.letter, count: section.count)
                        // Stays at the top of the screen as long as its section is there.
                        .visualEffect { header, proxy in
                            header.offset(y: min(max(0, -proxy.frame(in: .scrollView).minY), travel))
                        }
                        .layoutValue(key: PlacementKey.self, value: frame)
                        .zIndex(1)
                }
            }
        }
        .background { if let scroller { PosterGridAnchor(scroller: scroller, letterTops: letterTops(layout)) } }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { width = $0 })
        .onGeometryChange(for: Range<Int>.self) { proxy in
            layout.items(near: proxy.bounds(of: .scrollView) ?? .zero)
        } action: { range in
            preload(from: mounted, to: range, columns: layout.columns)
            mounted = range
        }
        .onDisappear { preloader.cancel() }
    }

    private func letterTops(_ layout: PosterGridLayout) -> [String: CGFloat] {
        guard let letters, width > 0 else { return [:] }
        return Dictionary(uniqueKeysWithValues: letters.enumerated().map { ($1.letter, layout.headerFrame(ofSection: $0).minY) })
    }

    private struct Cell: Identifiable {
        let index: Int
        let movie: Movie
        var id: String { movie.id }
    }

    /// The posters of the next two rows are read and decoded before their cards exist.
    private func preload(from old: Range<Int>, to new: Range<Int>, columns: Int) {
        let positions = PosterPreloader.positions(from: old, to: new, ahead: columns * 2, count: items.count)
        preloader.load(positions.compactMap { model.imageURL(items[$0], .primary, height: imageHeight) })
    }
}

/// Scrolls a `PosterGrid` to a letter (A–Z bar), at its exact place. SwiftUI's `scrollTo` finds a view by its rank among
/// the others: it went to the wrong letter as cards came and went.
@MainActor
final class PosterGridScroller {
    fileprivate weak var anchor: NSView?
    fileprivate var letterTops: [String: CGFloat] = [:]

    /// At once: an animation would build every row on the way.
    func scroll(to letter: String) {
        guard let top = letterTops[letter], let anchor, let scrollView = anchor.enclosingScrollView,
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let target = anchor.convert(NSPoint(x: 0, y: top), to: document).y
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(target, max(0, document.frame.height - clip.bounds.height))))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Invisible view of the size of the grid: gives its scroll view and its place in it to `PosterGridScroller`.
private struct PosterGridAnchor: NSViewRepresentable {
    let scroller: PosterGridScroller
    let letterTops: [String: CGFloat]

    func makeNSView(context: Context) -> NSView { FlippedView() }

    func updateNSView(_ view: NSView, context: Context) {
        scroller.anchor = view
        scroller.letterTops = letterTops
    }

    /// Measured from the top, like SwiftUI.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct PlacementKey: LayoutValueKey {
    static let defaultValue = CGRect.zero
}

/// Puts each subview in the frame it asks for.
private struct ExactPlacement: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let frame = subview[PlacementKey.self]
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Exact place of every card and header of a `PosterGrid` (pure functions, tested).
struct PosterGridLayout: Equatable {
    static let columnSpacing: CGFloat = 18
    static let rowSpacing: CGFloat = 22

    let columns: Int
    let height: CGFloat
    private let cardSize: CGSize
    private let leading: CGFloat
    private let headerHeight: CGFloat
    private let blocks: [Block]
    private let itemCount: Int

    /// A letter and its cards, or the whole grid without letters. `top`: its header, `rowsTop`: its first row.
    private struct Block: Equatable {
        let top: CGFloat
        let rowsTop: CGFloat
        let bottom: CGFloat
        let firstItem: Int
        let isEmpty: Bool
    }

    /// Distance from one row to the next.
    private var stride: CGFloat { cardSize.height + Self.rowSpacing }

    /// `sections`: number of cards under each header, nil for a grid without headers.
    init(width: CGFloat, columnRange: (min: CGFloat, max: CGFloat), cardAspectRatio: Double, captionHeight: CGFloat,
         headerHeight: CGFloat, itemCount: Int, sections: [Int]?, isCentered: Bool = false) {
        // As many columns of the minimum width as possible, then widened to fill the row.
        let columns = max(1, Int((width + Self.columnSpacing) / (columnRange.min + Self.columnSpacing)))
        let cardWidth = max(0, min(columnRange.max, (width - CGFloat(columns - 1) * Self.columnSpacing) / CGFloat(columns)))
        // Whole points: the rows stay sharp, and every one has the same height on screen.
        let size = CGSize(width: cardWidth, height: (cardWidth / max(cardAspectRatio, 0.1)).rounded() + captionHeight)
        let used = CGFloat(columns) * cardWidth + CGFloat(columns - 1) * Self.columnSpacing

        var blocks: [Block] = []
        var y: CGFloat = 0
        var first = 0
        for count in sections ?? [itemCount] {
            let rowsTop = sections == nil ? y : y + headerHeight + Self.rowSpacing
            let rows = (count + columns - 1) / columns
            let bottom = rowsTop + CGFloat(rows) * (size.height + Self.rowSpacing) - Self.rowSpacing
            blocks.append(Block(top: y, rowsTop: rowsTop, bottom: bottom, firstItem: first, isEmpty: count < 1))
            first += count
            y = bottom + Self.rowSpacing
        }
        self.columns = columns
        self.cardSize = size
        self.headerHeight = headerHeight
        self.blocks = blocks
        self.itemCount = width > 0 ? itemCount : 0
        leading = isCentered ? max(0, (width - used) / 2) : 0
        height = width > 0 && itemCount > 0 ? max(0, y - Self.rowSpacing) : 0
    }

    func frame(ofItem index: Int) -> CGRect {
        guard let block = blocks.last(where: { $0.firstItem <= index && !$0.isEmpty }) else { return .zero }
        let (row, column) = (index - block.firstItem).quotientAndRemainder(dividingBy: columns)
        return CGRect(
            origin: CGPoint(x: leading + CGFloat(column) * (cardSize.width + Self.columnSpacing), y: block.rowsTop + CGFloat(row) * stride),
            size: cardSize
        )
    }

    func headerFrame(ofSection index: Int) -> CGRect {
        CGRect(x: 0, y: blocks[index].top, width: CGFloat(columns) * (cardSize.width + Self.columnSpacing) - Self.columnSpacing,
               height: headerHeight)
    }

    /// How far a header can go down before the next one pushes it away.
    func headerTravel(ofSection index: Int) -> CGFloat {
        max(0, blocks[index].bottom - blocks[index].top - headerHeight)
    }

    /// The cards that must exist when `visible` is on screen: those shown and about one row on each side.
    /// They come in one after the other as the scroll goes on, and not a whole row in the same frame.
    func items(near visible: CGRect) -> Range<Int> {
        guard itemCount > 0, visible.height > 0 else { return 0..<0 }
        let margin = stride * 1.25
        let step = stride / CGFloat(columns)
        // Bottom: the cards of a row from left to right. Top: the same thing backwards.
        let end = firstIndex { frame, column in frame.minY + CGFloat(column) * step >= visible.maxY + margin }
        let start = firstIndex { frame, column in frame.maxY - CGFloat(columns - 1 - column) * step > visible.minY - margin }
        return min(start, end)..<max(start, end)
    }

    /// First card for which `condition` is true, knowing that it stays true for the following ones.
    private func firstIndex(where condition: (CGRect, Int) -> Bool) -> Int {
        var low = 0, high = itemCount
        while low < high {
            let middle = (low + high) / 2
            guard let block = blocks.last(where: { $0.firstItem <= middle && !$0.isEmpty }) else { return low }
            if condition(frame(ofItem: middle), (middle - block.firstItem) % columns) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Loads the posters of the next rows, a few at a time and in the direction of the scroll.
@MainActor
final class PosterPreloader {
    private var wanted: [URL] = []
    private var workers: [UUID: Task<Void, Never>] = [:]
    private static let parallelLoads = 3

    /// Positions to load when the cards that exist go from `old` to `new` (pure function, tested).
    nonisolated static func positions(from old: Range<Int>, to new: Range<Int>, ahead: Int, count: Int) -> [Int] {
        new.lowerBound < old.lowerBound
            ? Array((max(0, new.lowerBound - ahead)..<new.lowerBound).reversed())
            : Array(new.upperBound..<max(new.upperBound, min(count, new.upperBound + ahead)))
    }

    /// Replaces what was waiting: after a quick scroll, the rows already passed are no longer worth loading.
    func load(_ urls: [URL]) {
        wanted = urls.filter { ImageCache.shared.memoryImage(forKey: ImageCache.shared.cacheKey(for: $0)) == nil }
        while workers.count < min(Self.parallelLoads, wanted.count) {
            let id = UUID()
            workers[id] = Task {
                while !Task.isCancelled, !wanted.isEmpty {
                    let next = wanted.removeFirst()
                    _ = try? await ImageCache.shared.loadImage(
                        forKey: ImageCache.shared.cacheKey(for: next), from: next, priority: .utility)
                }
                workers[id] = nil
            }
        }
    }

    func cancel() {
        workers.values.forEach { $0.cancel() }
        workers = [:]
        wanted = []
    }
}
