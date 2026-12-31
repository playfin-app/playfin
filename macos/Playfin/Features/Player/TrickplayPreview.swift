import CoreGraphics
import Foundation
import ImageIO
import Observation

/// Pictures shown above the seek bar ("trickplay"). The server gives them grouped on sheets of 100: a sheet is
/// downloaded the first time the mouse passes over its part of the video, then the thumbnails are cut out of it.
///
/// Memory: a decoded sheet weighs about 20 MB. Only a few stay decoded; the others are kept as they came (JPEG, less
/// than 1 MB each), so that coming back to them needs no download.
@MainActor
@Observable
final class TrickplayPreview {
    typealias Fetch = @Sendable (TrickplayInfo, UInt32) async -> Data?

    /// Nil: no pictures for this video, the bar only shows the time.
    private(set) var info: TrickplayInfo?
    private var decoded: [UInt32: CGImage] = [:]

    static let maxDecodedSheets = 3
    @ObservationIgnored private var recentSheets: [UInt32] = []
    @ObservationIgnored private var files: [UInt32: Data] = [:]
    /// Not asked again before the mouse comes back on the bar: a missing sheet must not be requested at every move.
    @ObservationIgnored private var failed = Set<UInt32>()
    @ObservationIgnored private var fetch: Fetch?
    @ObservationIgnored private var wantedSheet: UInt32?
    @ObservationIgnored private var loading: Task<Void, Never>?

    func start(_ info: TrickplayInfo, fetch: @escaping Fetch) {
        reset()
        self.info = info
        self.fetch = fetch
    }

    /// New video, or playback over: everything is freed.
    func reset() {
        loading?.cancel()
        loading = nil
        info = nil
        fetch = nil
        wantedSheet = nil
        decoded = [:]
        recentSheets = []
        files = [:]
        failed = []
    }

    /// The mouse is at this instant of the bar: gets its sheet ready. One download at a time; the sheets passed over
    /// meanwhile are skipped, only the last one wanted is loaded.
    func request(at seconds: Double) {
        guard let sheet = tile(at: seconds)?.sheet else { return }
        wantedSheet = sheet
        guard decoded[sheet] == nil else {
            markRecent(sheet)
            return
        }
        guard loading == nil, !failed.contains(sheet) else { return }
        loading = Task { await loadWantedSheets() }
    }

    /// The mouse left the bar.
    func hoverEnded() {
        wantedSheet = nil
        failed = []
    }

    /// Picture of this instant, or nil while its sheet is on its way.
    func thumbnail(at seconds: Double) -> CGImage? {
        guard let tile = tile(at: seconds), let sheet = decoded[tile.sheet] else { return nil }
        let rect = CGRect(x: Int(tile.x), y: Int(tile.y), width: Int(tile.width), height: Int(tile.height))
        return sheet.cropping(to: rect)
    }

    /// Size of the preview for this video, in points: 240 wide, less for a tall picture.
    var displaySize: CGSize? {
        info.map { Self.displaySize(width: $0.width, height: $0.height) }
    }

    nonisolated static func displaySize(width: UInt32, height: UInt32, limit: CGSize = CGSize(width: 240, height: 160)) -> CGSize {
        guard width > 0, height > 0 else { return .zero }
        let scale = min(limit.width / CGFloat(width), limit.height / CGFloat(height))
        return CGSize(width: (CGFloat(width) * scale).rounded(), height: (CGFloat(height) * scale).rounded())
    }

    private func tile(at seconds: Double) -> TrickplayTile? {
        guard let info, seconds.isFinite else { return nil }
        return trickplayTile(info: info, positionMs: UInt64(max(0, seconds) * 1000))
    }

    private func loadWantedSheets() async {
        while let sheet = wantedSheet, decoded[sheet] == nil, !failed.contains(sheet), let info, let fetch {
            var data = files[sheet]
            if data == nil { data = await fetch(info, sheet) }
            let image = if let data { await Self.decode(data) } else { CGImage?.none }
            // Another video meanwhile: this sheet is not its own.
            guard !Task.isCancelled else { return }
            if let data, let image {
                files[sheet] = data
                decoded[sheet] = image
                markRecent(sheet)
            } else {
                failed.insert(sheet)
            }
        }
        loading = nil
    }

    private func markRecent(_ sheet: UInt32) {
        recentSheets.removeAll { $0 == sheet }
        recentSheets.append(sheet)
        while recentSheets.count > Self.maxDecodedSheets {
            decoded[recentSheets.removeFirst()] = nil
        }
    }

    /// Off the main thread: decoding a sheet takes tens of milliseconds.
    private nonisolated static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
