import XCTest
import SwiftUI
@testable import Playfin

/// Renders a few screens to PNG for the README (`docs/screenshots/`), without a server or a system screenshot.
/// Only runs on demand: `RENDER_SCREENSHOTS=1` in the test environment.
@MainActor
final class ScreenshotTests: XCTestCase {
    private var outputDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["RENDER_SCREENSHOTS"], !path.isEmpty, path != "0" else {
            return nil
        }
        return URL(fileURLWithPath: path == "1" ? FileManager.default.currentDirectoryPath : path)
    }

    private func render<V: View>(_ view: V, size: CGSize, name: String, to dir: URL, scheme: ColorScheme = .dark) throws {
        let window = show(view, size: size, scheme: scheme)
        // Long enough for what comes just after a page has opened (cast, cards beside the screen).
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        try save(window, name: name, to: dir)
    }

    /// For a screen that asks a (fake) server for its content: the run loop alone does not let its tasks go on.
    private func renderOnceLoaded<V: View>(_ view: V, size: CGSize, name: String, to dir: URL, scheme: ColorScheme = .dark) async throws {
        let window = show(view, size: size, scheme: scheme)
        try await Task.sleep(for: .seconds(2))
        try save(window, name: name, to: dir)
    }

    private func show<V: View>(_ view: V, size: CGSize, scheme: ColorScheme) -> NSWindow {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func save(_ window: NSWindow, name: String, to dir: URL) throws {
        let host = try XCTUnwrap(window.contentView)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return XCTFail("rendering impossible") }
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    // MARK: Demo data (no server: images drawn and put in the memory cache)

    /// Demo artwork: a sky gradient, a glowing sun and layered mountains (no real poster is used).
    private func demoImage(_ seed: Int, size: CGSize, title: String) -> NSImage {
        let palette: [(NSColor, NSColor)] = [
            (.systemIndigo, .systemOrange), (.systemPurple, .systemPink), (.systemTeal, .systemBlue),
            (.systemBlue, .systemPurple), (.systemRed, .systemOrange), (.systemGreen, .systemTeal)
        ]
        let (top, bottom) = palette[seed % palette.count]
        let rect = NSRect(origin: .zero, size: size)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(starting: bottom.blended(withFraction: 0.2, of: .black) ?? bottom,
                   ending: top.blended(withFraction: 0.7, of: .black) ?? top)?.draw(in: rect, angle: 90)

        // Sun with a soft glow.
        let sun = NSPoint(x: size.width * (0.3 + CGFloat(seed % 4) * 0.13), y: size.height * 0.52)
        let radius = min(size.width, size.height) * 0.14
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.55), bottom.withAlphaComponent(0)])?
            .draw(fromCenter: sun, radius: 0, toCenter: sun, radius: radius * 3.5, options: [])
        NSColor(calibratedWhite: 1, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: sun.x - radius, y: sun.y - radius, width: radius * 2, height: radius * 2)).fill()

        // Three mountain ranges, darker towards the front.
        for layer in 0..<3 {
            let path = NSBezierPath()
            let base = size.height * (0.42 - CGFloat(layer) * 0.12)
            path.move(to: NSPoint(x: 0, y: 0))
            path.line(to: NSPoint(x: 0, y: base))
            let peaks = 5 + layer
            for peak in 0...peaks {
                let x = size.width * CGFloat(peak) / CGFloat(peaks)
                let wave = sin(Double(peak * 7 + seed * 3 + layer * 5))
                path.line(to: NSPoint(x: x, y: base + size.height * (0.08 + 0.07 * CGFloat(wave))))
            }
            path.line(to: NSPoint(x: size.width, y: 0))
            path.close()
            (top.blended(withFraction: 0.55 + CGFloat(layer) * 0.15, of: .black) ?? top).setFill()
            path.fill()
        }

        if !title.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size.width / 10, weight: .heavy),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92)
            ]
            NSAttributedString(string: title, attributes: attributes)
                .draw(at: NSPoint(x: size.width * 0.08, y: size.height * 0.06))
        }
        image.unlockFocus()
        return image
    }

    private let demoOverviews = [
        "A cartographer follows an old map to the edge of the known world, where the sky meets a sea of mountains.",
        "Two siblings return to their mountain village and uncover the secret their family kept for forty years.",
        "When the last lighthouse keeper disappears, a young pilot must guide the night ships home.",
        "A team of climbers races a winter storm to reach a summit no one has seen since the war."
    ]

    private func demoMovie(_ index: Int, type: String = "Movie", name: String, series: String? = nil, played: Bool = false,
                           position: Int64 = 0) -> Movie {
        var movie = Movie(
            id: "demo-\(index)", name: name, sortName: nil, productionYear: Int32(2010 + index % 14), premiereDate: nil,
            runTimeTicks: 72_000_000_000, container: "mkv",
            overview: demoOverviews[index % demoOverviews.count],
            communityRating: 7.4, criticRating: nil, officialRating: "PG-13", genres: ["Adventure", "Drama"],
            dateCreated: nil, people: [], userData: UserData(playbackPositionTicks: position, played: played, playedPercentage: nil),
            seriesName: series, seriesId: series == nil ? nil : "demo-series", seasonId: nil, seasonName: nil,
            indexNumber: type == "Episode" ? Int32(index) : nil, parentIndexNumber: type == "Episode" ? 1 : nil, itemType: type,
            width: 3840, height: 2160, primaryBlurHash: nil, primaryImageAspectRatio: nil
        )
        movie.imageTags = [ImageTag(kind: "Primary", tag: "t\(index)")]
        movie.backdropImageTags = ["b\(index)"]
        return movie
    }

    private func seedImages(model: AppModel, items: [Movie], heights: [UInt32] = [240, 360, 400, 450, 500, 540, 600, 650, 850, 1080, 1440]) {
        for (index, item) in items.enumerated() {
            for (kind, size) in [(ImageKind.primary, CGSize(width: 300, height: 450)), (.backdrop, CGSize(width: 1280, height: 720))] {
                for height in heights {
                    if let url = model.imageURL(item, kind, height: height) {
                        let title = kind == .primary ? item.displayTitle : ""
                        ImageCache.shared.store(image: demoImage(index, size: size, title: title), forKey: ImageCache.shared.cacheKey(for: url))
                    }
                    if let url = model.episodeThumbnailURL(item, height: height) {
                        ImageCache.shared.store(image: demoImage(index + 2, size: CGSize(width: 640, height: 360), title: ""),
                                                forKey: ImageCache.shared.cacheKey(for: url))
                    }
                }
            }
        }
    }

    /// Sheet of 10 × 10 demo thumbnails, for the pictures above the seek bar.
    private func demoSheet() throws -> Data {
        let sheet = NSImage(size: CGSize(width: 1600, height: 900))
        sheet.lockFocus()
        for index in 0..<100 {
            let image = demoImage(index, size: CGSize(width: 160, height: 90), title: "\(index)")
            image.draw(in: NSRect(x: (index % 10) * 160, y: 900 - (index / 10 + 1) * 90, width: 160, height: 90))
        }
        sheet.unlockFocus()
        return try XCTUnwrap(sheet.tiffRepresentation)
    }

    /// The seek bar with the mouse in its middle, near its left end, and without any picture.
    func testRenderSeekBarPreview() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let sheet = try demoSheet()
        let preview = TrickplayPreview()
        preview.start(TrickplayInfo(sourceId: "f", width: 160, height: 90, columns: 10, rows: 10, count: 100, intervalMs: 60_000)) { _, _ in sheet }
        preview.request(at: 0)
        for _ in 0..<100 where preview.thumbnail(at: 0) == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let controller = PlayerController()
        controller.duration = 5400
        controller.currentTime = 1234
        controller.chapters = [ChapterItem(index: 0, title: "Opening", timeSeconds: 0), ChapterItem(index: 1, title: "The storm", timeSeconds: 2000)]
        try render(
            ZStack {
                Color(white: 0.3)
                VStack(spacing: 190) {
                    PlayerScrubber(controller: controller, trickplay: preview, hoverX: 350)
                    PlayerScrubber(controller: controller, trickplay: preview, hoverX: 5)
                    PlayerScrubber(controller: controller, hoverX: 350)
                }
                .padding(.horizontal, 50)
                .padding(.top, 150)
            },
            size: CGSize(width: 800, height: 640), name: "check-seek-preview", to: dir
        )
    }

    /// The bottom of a movie page (bonuses, similar titles) and its buttons with a trailer.
    func testRenderRelatedContent() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let model = AppModel()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://demo.example.com", serverId: "demo", userId: "demo", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-demo").path
        )
        let movies = (1...8).map { demoMovie($0, name: ["Horizon", "The Shadows", "Odyssey", "Vertigo", "North", "Atlas", "Echo", "Light"][$0 - 1]) }
        let bonus = [("The making of", "BehindTheScenes"), ("The lost village, a longer scene than the others", "DeletedScene"), ("Unknown", "Sample")]
            .enumerated().map { ItemExtra(item: demoMovie(30 + $0.offset, type: "Video", name: $0.element.0), kind: $0.element.1) }
        seedImages(model: model, items: movies + bonus.map(\.item), heights: [360, 600, 1440])
        var content = RelatedContent()
        content.extras = bonus
        content.similar = Array(movies.dropFirst())
        try render(
            RelatedSections(content: content).padding(.horizontal, Theme.Spacing.screenMargin).padding(.vertical, 30)
                .background(Theme.Colors.background).environment(model),
            size: CGSize(width: 1280, height: 660), name: "check-related", to: dir
        )
        model.relatedCache[movies[0].id] = RelatedContent(
            extras: ItemExtras(trailers: [], trailerLinks: [TrailerLink(url: "https://videos.example.com/watch?v=1", name: nil)], features: []),
            similar: content.similar
        )
        model.remember(movies)
        try render(MovieDetailView(movie: movies[0]).environment(model),
                   size: CGSize(width: 1280, height: 1100), name: "check-movie-trailer", to: dir)
    }

    private func demoVersion(_ id: String, name: String?, width: Int32, height: Int32, range: String, codec: String, bytes: Int64) -> MediaVersion {
        MediaVersion(
            id: id, name: name, sizeBytes: bytes, bitrate: nil, runTimeTicks: nil,
            info: MediaInfo(container: "mkv", videoCodec: codec, width: width, height: height, videoRange: range, audio: [], subtitles: [])
        )
    }

    /// Window that lists the files of a movie.
    func testRenderVersions() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let versions = [
            demoVersion("a", name: "2160p", width: 3840, height: 2160, range: "DOVIWithHDR10", codec: "hevc", bytes: 48_000_000_000),
            demoVersion("b", name: "Extended cut with a rather long name that does not fit", width: 1920, height: 1080, range: "SDR", codec: "h264",
                        bytes: 8_400_000_000),
            demoVersion("c", name: nil, width: 1280, height: 720, range: "SDR", codec: "h264", bytes: 900_000_000)
        ]
        try render(
            VersionPopover(versions: versions, selectedId: "b") { _ in }.background(Color(white: 0.16)),
            size: CGSize(width: 340, height: 210), name: "check-popover-versions", to: dir
        )
    }

    /// Quality in the options window, and the player waiting for a conversion.
    func testRenderConversion() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        try render(
            VStack(spacing: 0) {
                OptionsPopover(controller: PlayerController(), quality: .original, close: {})
                OptionsPopover(controller: PlayerController(), quality: .medium, close: {})
                ConversionNotice().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
            }.background(Color(white: 0.16)),
            size: CGSize(width: 340, height: 700), name: "check-quality", to: dir
        )
    }

    /// Sound, second subtitles, sleep timer, question and message of the player.
    func testRenderPlayerComfort() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let model = AppModel()
        let controller = PlayerController()
        let subtitles = [("fre", true, false), ("eng", false, true), ("eng", false, false), ("ger", false, false)].enumerated().map { index, track in
            TrackItem(id: index + 1, type: "sub", title: "", language: track.0, isSelected: track.1, codec: "subrip", isSecond: track.2)
        }
        let stereo = PlayerController()
        stereo.audioChannelCount = 2
        controller.voices = "strong"
        controller.update(
            position: 600, duration: 5400, isPaused: false, volume: 80, isMuted: false, speed: 1,
            audioTracks: [TrackItem(id: 1, type: "audio", title: "", language: "eng", isSelected: true, codec: "eac3", channels: 6)],
            subtitleTracks: subtitles, selectedAudioId: 1, selectedSubtitleId: 1, selectedSecondSubtitleId: 2
        )
        controller.setSubtitleDelay(of: 2, to: 1.5)
        let alone = PlayerController()
        alone.subtitleTracks = Array(subtitles.prefix(1))
        alone.selectedSubtitleId = 1
        try render(
            HStack(alignment: .top, spacing: 20) {
                ForEach([controller, alone, stereo].indices, id: \.self) { index in
                    SubtitleSettingsSheet(controller: [controller, alone, stereo][index], settings: model.settings)
                }
            }.padding(20).background(Color.gray),
            size: CGSize(width: 1360, height: 440), name: "check-subtitle-settings", to: dir
        )
        model.sleepTimer.start(.minutes(30))
        let film = demoMovie(1, type: "Movie", name: "Alone")
        try render(
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 0) {
                    TrackPopover(kind: .audio, groups: controller.audioGroups, isActive: true, onSelect: { _ in }, onDisable: nil)
                    SoundOptions(settings: model.settings, controller: controller)
                    SoundOptions(settings: model.settings, controller: stereo)
                }.background(Color(white: 0.16))
                VStack(spacing: 0) {
                    TrackPopover(kind: .subtitles, groups: controller.subtitleGroups, isActive: true, onSelect: { _ in }, onDisable: {}, onSettings: {})
                    SecondSubtitlesPicker(controller: controller)
                    FindSubtitlesButton(access: .allowed) {}
                }.background(Color(white: 0.16))
                OptionsPopover(controller: controller, movie: film, quality: .original, close: {}).background(Color(white: 0.16))
            }.environment(model).padding(20),
            size: CGSize(width: 1040, height: 620), name: "check-comfort-popovers", to: dir
        )
        try render(
            ZStack {
                Color.gray
                StillWatchingCard(next: film, onContinue: {}, onStop: {})
                VStack {
                    PlayerNoticeView(notice: PlayerNotice(text: "Picture saved in Pictures ▸ Playfin", systemImage: "camera", file: dir))
                    Spacer()
                    SleepTimerBadge(timer: model.sleepTimer)
                }.padding(20)
            }.environment(\.colorScheme, .dark),
            size: CGSize(width: 900, height: 480), name: "check-comfort-cards", to: dir
        )
        model.sleepTimer.cancel()
        controller.preferredSubtitleLanguages = ["fr", "nl"]
        func found(_ name: String, exact: Bool = false, machine: Bool = false, sdh: Bool = false, downloads: Int64) -> OnlineSubtitle {
            OnlineSubtitle(id: name, name: name, provider: "Open Subtitles", format: "srt", rating: 7.5, downloads: downloads,
                           isExactMatch: exact, isMachineTranslated: machine, isForced: false, isHearingImpaired: sdh)
        }
        let playback = Playback(movie: film, url: "http://localhost/v", httpHeader: "", startSeconds: 0, subtitles: [])
        try render(
            ZStack {
                Color.gray
                SubtitleSearchSheet(target: SubtitleTarget(playback), preferredLanguages: ["fr", "nl"], language: "fr", search: SubtitleSearch(state: .found([
                    found("Alone.S03E01.1080p.WEB.H264-GROUP", exact: true, downloads: 12_840),
                    found("Alone 3x01 A New Land (a rather long name that does not fit on one line at all).srt", sdh: true, downloads: 420),
                    found("Alone.S03E01.720p", machine: true, downloads: 9)
                ]), language: "fr"), onClose: {}, onAdded: { _ in })
            }.environment(model).environment(\.colorScheme, .dark),
            size: CGSize(width: 700, height: 520), name: "check-subtitle-search", to: dir
        )
    }

    /// Page of an episode, with its season under it; and what is said when the server lacks a plugin.
    func testRenderEpisodePage() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let server = try await MockHttpServer.start(handler: { request in
            if request.hasPrefix("GET /Plugins") { return (200, "[]") }
            guard request.contains("/Episodes") else { return (200, #"{"Items":[],"TotalRecordCount":0}"#) }
            let items = (1...8).map { number in
                #"{"Id":"e\#(number)","Name":"Title number \#(number)","Type":"Episode","SeriesId":"show","SeriesName":"One Piece","SeasonId":"s1","#
                    + #""IndexNumber":\#(number),"ParentIndexNumber":1,"RunTimeTicks":14400000000,"Overview":"What happens in this episode, in a few words."}"#
            }
            return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":8}"#)
        })
        defer { server.stop() }
        let model = AppModel()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://127.0.0.1:\(server.port)", serverId: "s", userId: "u", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-\(UUID().uuidString)").path
        )
        var episode = demoMovie(4, type: "Episode", name: "Title number 4")
        episode.id = "e4"
        (episode.seriesId, episode.seriesName, episode.seasonId, episode.indexNumber, episode.parentIndexNumber) = ("show", "One Piece", "s1", 4, 1)
        model.remember([episode])
        try await renderOnceLoaded(
            MovieDetailView(movie: episode).environment(model), size: CGSize(width: 1280, height: 1000), name: "check-episode-page", to: dir
        )
        // A film and a series side by side: their titles start at the same height.
        var (film, show) = (demoMovie(1, type: "Movie", name: "A film"), demoMovie(2, type: "Series", name: "A series"))
        (film.id, show.id) = ("film", "show")
        model.remember([film, show])
        try await renderOnceLoaded(
            HStack(spacing: 0) { MovieDetailView(movie: film); SeriesDetailView(series: show) }.environment(model),
            size: CGSize(width: 1800, height: 1000), name: "check-film-and-series", to: dir
        )
        try await renderOnceLoaded(
            HStack(spacing: 40) {
                LyricsView(song: demoMovie(9, type: "Audio", name: "Song"), controller: PlayerController()).frame(width: 500, height: 260)
                FindSubtitlesButton(access: .refused) {}.padding(.top, 16).background(Color(white: 0.16))
            }.background(Theme.Colors.background).environment(model),
            size: CGSize(width: 900, height: 280), name: "check-missing-plugin", to: dir
        )
    }

    /// Downloads: a card for a series, its episodes, and the automatic ones.
    func testRenderDownloadedSeries() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let model = AppModel()
        let episodes = [(1, 1, "I'm Luffy!"), (1, 2, "The great swordsman appears"), (2, 1, "The first line of defense")].enumerated().map { index, entry in
            var item = demoMovie(index + 1, type: "Episode", name: entry.2)
            (item.seriesId, item.seriesName) = ("one", "One Piece")
            (item.parentIndexNumber, item.indexNumber) = (Int32(entry.0), Int32(entry.1))
            return item
        }
        seedImages(model: model, items: episodes)
        let series = try XCTUnwrap(DownloadedSeries.all(in: episodes).first)
        try render(
            VStack(alignment: .leading, spacing: 24) {
                HStack { Spacer(); NextEpisodesMenu(settings: model.settings) }
                HStack(alignment: .top, spacing: 30) {
                    DownloadedSeriesCard(series: series).frame(width: 150)
                    VStack(alignment: .leading, spacing: 20) { DownloadedSeasons(series: series) }
                }
            }.padding(24).background(Theme.Colors.background).environment(model),
            size: CGSize(width: 900, height: 520), name: "check-downloaded-series", to: dir, scheme: .dark
        )
    }

    /// Lyrics, queue, bookmarks, menu bar, groups, requests and headers.
    func testRenderExtras() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let server = try await MockHttpServer.start(handler: { request in
            if request.contains("/Lyrics") {
                let lines = ["The night is long", "And the road is wide", "", "I hear the sea on the other side of the hill, and it calls my name",
                             "Far from the town", "Where the river goes down"]
                let json = lines.enumerated().map { #"{"Text":"\#($1)","Start":\#($0 * 100_000_000)}"# }.joined(separator: ",")
                return (200, #"{"Lyrics":[\#(json)]}"#)
            }
            if request.contains("/api/v1/settings/public") { return (200, #"{"vapidPublic":"k"}"#) }
            if request.contains("/api/v1/status") { return (200, #"{"version":"3.1.0"}"#) }
            if request.contains("/SyncPlay/List") {
                return (200, #"[{"GroupId":"g","GroupName":"Friday evening","Participants":["Ana","Bo","Chloe"]}]"#)
            }
            if request.contains("/api/v1/search") {
                let title = { (id: Int, kind: String, name: String, status: Int) in
                    #"{"id":\#(id),"mediaType":"\#(kind)","title":"\#(name)","releaseDate":"202\#(id)-01-01","mediaInfo":{"status":\#(status)},"#
                        + #""overview":"A long summary that tells what happens in this title, on two lines at the most, and not one more."}"#
                }
                let all = [title(1, "movie", "Alone at last", 1), title(2, "tv", "Alone: the series", 4), title(3, "movie", "Not alone", 2)]
                return (200, #"{"results":[\#(all.joined(separator: ","))]}"#)
            }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        }, cookie: "connect.sid=abc")
        defer { server.stop() }
        let model = AppModel()
        let address = "http://127.0.0.1:\(server.port)"
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: address, serverId: "s", userId: "u", accessToken: "t"), cacheDir: FileManager.default.temporaryDirectory.path
        )
        let songs = (1...6).map { demoMovie($0, type: "Audio", name: "Song number \($0)") }
        seedImages(model: model, items: songs)
        model.playAudioQueue(songs, startingAt: 1)
        model.showsLyrics = true
        let controller = model.musicController
        controller.duration = 214
        controller.currentTime = 33
        controller.isVideoShown = true
        let playback = try XCTUnwrap(model.musicPlayback)
        try await renderOnceLoaded(
            ExpandedMusicPlayerView(playback: playback).environment(model), size: CGSize(width: 1200, height: 760), name: "check-lyrics", to: dir
        )
        model.requests.open(profile: "render")
        _ = try await model.requests.connect(to: address, username: "a", password: "b")
        defer { _ = model.requests.disconnect() }
        let form = { Form { RequestsSection() }.formStyle(.grouped).environment(model) }
        try await renderOnceLoaded(form(), size: CGSize(width: 640, height: 260), name: "check-requests-one-address", to: dir)
        _ = try await model.requests.addAddress("https://requests.example.com")
        try await renderOnceLoaded(form(), size: CGSize(width: 640, height: 300), name: "check-requests-two-addresses", to: dir)
        model.bookmarks.open(profile: "render", in: dir)
        defer { try? FileManager.default.removeItem(at: dir.appendingPathComponent("bookmarks")) }
        let popovers = HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 20) {
                QueuePopover(items: songs, currentItemId: songs[1].id, onSelect: { _ in }).background(Color(white: 0.16))
                QueuePopover(items: (1...103).map { demoMovie($0, type: "Audio", name: "Song number \($0)") }, currentItemId: "", onSelect: { _ in })
                    .defaultScrollAnchor(.bottom).background(Color(white: 0.16))
            }
            VStack(spacing: 20) {
                MusicOptions(song: songs[1]).background(Color(white: 0.16))
                HStack(spacing: 20) { MiniBarCover(song: songs[1], isHovered: false); MiniBarCover(song: songs[1], isHovered: true) }
            }
            VStack(spacing: 20) {
                MenuBarPlayer().background(Color(white: 0.2))
                TogetherPanel(video: (movie: songs[0], seconds: { 0 })).padding(18).frame(width: 320).background(Color(white: 0.16))
            }
        }
        try await renderOnceLoaded(
            popovers.environment(model).padding(20), size: CGSize(width: 1080, height: 620), name: "check-extras-popovers", to: dir
        )

        let books = (1...2).map { demoMovie($0 + 10, type: "AudioBook", name: "Part \($0)") }
        seedImages(model: model, items: books)
        model.playAudioQueue(books)
        controller.duration = 4000
        for (seconds, name) in [(120.0, "The storm"), (1500, "Where the letter is read aloud, a rather long name"), (3000, "Part 1")] {
            model.bookmarks.add(itemId: books[0].id, seconds: seconds, name: name)
        }
        model.bookmarks.add(itemId: books[1].id, seconds: 65, name: "The end")
        try await renderOnceLoaded(
            HStack(alignment: .top, spacing: 20) {
                BookmarksPopover(close: {}).background(Color(white: 0.16))
            }.environment(model).padding(20),
            size: CGSize(width: 920, height: 420), name: "check-extras-bookmarks", to: dir
        )
        let results = SearchResults()
        await results.searchOutside("alone", in: model, delay: .zero)
        try await renderOnceLoaded(
            MissingTitles(titles: results.toAdd(model.requests), results: results).environment(model).padding(30)
                .frame(maxHeight: .infinity, alignment: .top).background(Theme.Colors.background),
            size: CGSize(width: 960, height: 420), name: "check-extras-requests", to: dir
        )
        model.stopMusic()
    }

    /// A real HDR file, given by `HDR_FILE`: the picture taken must look like an ordinary one.
    func testCaptureOfAnHDRFile() async throws {
        guard let dir = outputDirectory, let path = ProcessInfo.processInfo.environment["HDR_FILE"] else { throw XCTSkip("HDR_FILE not set") }
        let player = RealPlayer(movie: demoMovie(1, type: "Movie", name: "HDR"))
        defer { player.close() }
        player.play(URL(fileURLWithPath: path))
        for _ in 0..<500 where !player.controller.isVideoShown { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(600))
        let frame = await player.view.captureFrame(withSubtitles: true)
        print("HDR capture: \(player.controller.dynamicRange), \(frame.map { "\($0.width)x\($0.height) HDR \($0.isHDR)" } ?? "none")")
        _ = try CaptureFile.save(try XCTUnwrap(frame?.image()), name: "check-hdr", in: dir)
    }

    private func makeListItem(_ index: Int) -> Movie { demoMovie(index, type: index == 4 ? "Audio" : "Movie", name: "") }

    /// Page of a playlist (films and an episode) and the window that adds to a list, over a fake server.
    func testRenderLists() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let items = #"""
        {"Items":[
          {"Id":"demo-1","Name":"Horizon","Type":"Movie","ProductionYear":2011,"RunTimeTicks":72000000000,"PlaylistItemId":"e1","UserData":{"Played":true,"PlaybackPositionTicks":0}},
          {"Id":"demo-2","Name":"The Crossing","Type":"Episode","SeriesName":"The Explorers","IndexNumber":2,"ParentIndexNumber":1,"RunTimeTicks":27000000000,"PlaylistItemId":"e2"},
          {"Id":"demo-3","Name":"Odyssey, a film with a title far too long to be shown whole on a single line of this page","Type":"Movie","ProductionYear":2013,"RunTimeTicks":81000000000,"PlaylistItemId":"e3"},
          {"Id":"demo-4","Name":"Main theme","Type":"Audio","RunTimeTicks":2280000000,"PlaylistItemId":"e4"}]}
        """#
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("/Playlists/"), line.contains("/Items") {
                // One, two, three then four different covers.
                let count = line.contains("/c1/") ? 1 : line.contains("/c2/") ? 2 : line.contains("/c3/") ? 3 : 4
                guard line.contains("limit=") else { return (200, items) }
                return (200, #"{"Items":["# + (1...count).map { #"{"Id":"demo-\#($0)","Name":"x","Type":"Movie","PlaylistItemId":"e\#($0)","ImageTags":{"Primary":"t\#($0)"}}"# }
                    .joined(separator: ",") + "]}")
            }
            if line.contains("/Playlists/p1/Users") { return (200, #"{"CanEdit":true}"#) }
            if line.contains("/Users/Me") { return (200, #"{"Policy":{"EnableCollectionManagement":true}}"#) }
            return (200, #"{"Items":[{"Id":"p1","Name":"Halloween","Type":"Playlist"},{"Id":"p2","Name":"Sunday films","Type":"Playlist"}]}"#)
        })
        defer { server.stop() }
        let model = AppModel()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://127.0.0.1:\(server.port)", serverId: "demo", userId: "demo", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-demo").path
        )
        var playlist = demoMovie(50, type: "Playlist", name: "Halloween")
        playlist.id = "p1"
        seedImages(model: model, items: (0...4).map { index in
            var item = makeListItem(index)
            item.imageTags = []
            item.backdropImageTags = []
            return item
        }, heights: [240])
        seedImages(model: model, items: (0...4).map(makeListItem), heights: [400])
        try await renderOnceLoaded(PlaylistDetailView(playlist: playlist).environment(model),
                   size: CGSize(width: 1100, height: 560), name: "check-playlist", to: dir)
        let cards = (1...4).map { index in
            var card = demoMovie(60 + index, type: "Playlist", name: "\(index) title\(index > 1 ? "s" : "")")
            card.id = "c\(index)"
            card.imageTags = [ImageTag(kind: "Primary", tag: "server")]
            card.primaryImageAspectRatio = 1
            return card
        }
        try await renderOnceLoaded(
            HStack(spacing: 18) { ForEach(cards, id: \.id) { PosterCard(movie: $0, aspectRatio: 1).frame(width: 180) } }
                .padding(24).background(Theme.Colors.background).environment(model),
            size: CGSize(width: 820, height: 260), name: "check-playlist-cards", to: dir
        )
        model.listRights = ListRights(collections: true, pictures: true)
        try await renderOnceLoaded(AddToListSheet(item: demoMovie(1, name: "Horizon")).environment(model).background(Color(white: 0.16)),
                   size: CGSize(width: 400, height: 470), name: "check-add-to-list", to: dir)
    }

    /// Home, a movie page and the Downloads screen with demo data: used to check
    /// the layout without a server (the files go to the requested folder, not into the repository).
    func testRenderRequestableTitle() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            let cast = ["Ada Lin", "Bo Marsh", "Cleo Dunn", "Dev Roy"].enumerated().map { #"{"id":\#($0),"name":"\#($1)","character":"Role \#($0)"}"# }.joined(separator: ",")
            switch line.components(separatedBy: "?")[0].replacingOccurrences(of: "GET /api/v1", with: "") {
            case "/movie/2":
                return (200, #"{"id":2,"title":"The Long Night","tagline":"Some doors stay open.","releaseDate":"1984-12-14","runtime":137,"voteAverage":7.6,"#
                    + #""overview":"A keeper alone in a lighthouse hears a voice on the radio that answers before he speaks. Winter comes, and the boat does not.","#
                    + #""genres":[{"name":"Drama"},{"name":"Mystery"}],"relatedVideos":[{"site":"YouTube","key":"abc","type":"Trailer"}],"#
                    + #""credits":{"cast":[\#(cast)],"crew":[{"id":9,"name":"Iris Vale","job":"Director"}]}}"#)
            case "/search":
                return (200, #"{"results":[{"id":2,"mediaType":"movie","title":"The Long Night","releaseDate":"1984-12-14","overview":"A keeper alone."},"#
                    + #"{"id":5,"mediaType":"tv","name":"Night Shift","firstAirDate":"2020-01-01","overview":"A ward, at night.","mediaInfo":{"status":2}}]}"#)
            case "/movie/2/recommendations":
                let others = (3...9).map { #"{"id":\#($0),"title":"Another film \#($0)","mediaInfo":{"status":\#($0 == 4 ? 5 : 1),"jellyfinMediaId":"x\#($0)"}}"# }
                return (200, #"{"results":[\#(others.joined(separator: ","))]}"#)
            default: return (200, #"{"version":"3.1.0"}"#)
            }
        }, cookie: "connect.sid=abc")
        defer { server.stop() }
        let model = AppModel()
        model.requests.open(profile: "render-title")
        _ = try await model.requests.connect(to: "http://127.0.0.1:\(server.port)", username: "a", password: "b")
        defer { _ = model.requests.disconnect() }
        try await renderOnceLoaded(
            RequestableTitleView(id: 2, kind: .movie, name: "The Long Night").environment(model),
            size: CGSize(width: 1280, height: 1150), name: "check-requestable", to: dir
        )

        // The smallest window, with every button: the last one deletes.
        let library = try await MockHttpServer.start(handler: { _ in (200, #"{"Items":[{"Id":"demo-5","Name":"x","Type":"Movie","CanDelete":true}]}"#) })
        defer { library.stop() }
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://127.0.0.1:\(library.port)", serverId: "demo", userId: "demo", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-\(UUID().uuidString)").path
        )
        try await renderOnceLoaded(
            MovieDetailView(movie: demoMovie(5, name: "The Great Journey", position: 30_000_000_000)).environment(model),
            size: CGSize(width: 980, height: 660), name: "check-delete-button", to: dir
        )
    }

    /// The search page in each of its states, with a fake server that plays both Jellyfin and the request server.
    func testRenderSearch() async throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let (films, shows) = (["Night Train", "The Long Night", "Nights of Glass", "Night Shift"], ["Night Watch", "City by Night"])
        let missing = ["Night Ferry", "The Night Gardener", "A Night in the Mountains of the Far North", "Midnight Run", "Nightfall", "Night Owls", "One Night"]
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            if line.hasPrefix("GET /api/v1/search") {
                let titles = missing.enumerated().map { index, name in
                    let isShow = index % 3 == 2
                    return #"{"id":\#(index),"mediaType":"\#(isShow ? "tv" : "movie")","\#(isShow ? "name" : "title")":"\#(name)","releaseDate":"\#(1990 + index)-01-01","#
                        + #""posterPath":"/p\#(index).jpg","mediaInfo":{"status":\#([1, 2, 4][index % 3])}}"#
                }
                return (200, #"{"results":[\#(titles.joined(separator: ","))]}"#)
            }
            guard line.contains("searchTerm=night&") else { return (200, #"{"Items":[],"version":"3.1.0"}"#) }
            func items(_ names: [String], _ type: String, _ first: Int) -> String {
                names.enumerated().map { #"{"Id":"n\#(first + $0)","Name":"\#($1)","Type":"\#(type)","ProductionYear":\#(1999 + first + $0)}"# }.joined(separator: ",")
            }
            let episodes = (1...4).map {
                #"{"Id":"e\#($0)","Name":"Night \#($0)","Type":"Episode","SeriesName":"Night Watch","ParentIndexNumber":1,"IndexNumber":\#($0),"Overview":"The city sleeps."}"#
            }.joined(separator: ",")
            if line.contains("parentId=lib-movies") { return (200, #"{"Items":[\#(items(films, "Movie", 0))]}"#) }
            if line.contains("parentId=lib-shows") { return (200, #"{"Items":[\#(items(shows, "Series", 10)),\#(episodes)]}"#) }
            if line.contains("parentId=lib-music") { return (200, #"{"Items":[\#(items(["Nocturnes", "Night Songs"], "MusicAlbum", 15))]}"#) }
            return (200, #"{"Items":[]}"#)
        }, cookie: "connect.sid=abc")
        defer { server.stop() }
        let model = AppModel()
        let address = "http://127.0.0.1:\(server.port)"
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: address, serverId: "demo", userId: "demo", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-\(UUID().uuidString)").path
        )
        model.libraries = [("lib-movies", "Movies", "movies"), ("lib-shows", "Shows", "tvshows"), ("lib-music", "Music", "music"), ("lib-books", "Audiobooks", "books")]
            .map { UserView(id: $0.0, name: $0.1, collectionType: $0.2, primaryBlurHash: nil) }
        model.requests.open(profile: "render-search")
        _ = try await model.requests.connect(to: address, username: "a", password: "b")
        defer { _ = model.requests.disconnect() }
        for text in ["night", "nightfall"] {
            guard case .results(let found) = await model.search(text) else { continue }
            seedImages(model: model, items: found.flatMap(\.items), heights: [540, 600])
        }
        for (index, title) in try await model.requests.search("night").enumerated() {
            guard let url = title.posterUrl.flatMap(URL.init(string:)) else { continue }
            ImageCache.shared.store(image: demoImage(index + 3, size: CGSize(width: 300, height: 450), title: title.title), forKey: ImageCache.shared.cacheKey(for: url))
        }
        func page(_ text: String, _ scope: SearchScope) -> some View {
            ZStack(alignment: .top) {
                SearchView(text: text, scope: scope)
                FloatingNavBar(activeSection: .search)
            }.environment(model)
        }
        let wide = CGSize(width: 1280, height: 860)
        for (name, text, scope, size) in [
            ("all", "night", SearchScope.all, wide), ("one", "night", .section("lib-shows"), wide), ("add", "night", .toAdd, wide),
            ("nothing", "nightfall", .all, wide), ("narrow", "night", .all, CGSize(width: 900, height: 700)), ("empty", "", .all, wide)
        ] {
            try await renderOnceLoaded(page(text, scope), size: size, name: "check-search-\(name)", to: dir)
        }
        try await renderOnceLoaded(page("night", .all), size: wide, name: "check-search-light", to: dir, scheme: .light)
    }

    func testRenderLayoutChecks() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let model = AppModel()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://demo.example.com", serverId: "demo", userId: "demo", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("jn-demo").path
        )
        let demoCast = [
            Person(id: "p1", name: "Denis Villeneuve", roleType: "Director", role: nil),
            Person(id: "p2", name: "Amy Adams", roleType: "Actor", role: "Louise Banks"),
            Person(id: "p3", name: "Jeremy Renner", roleType: "Actor", role: "Ian Donnelly"),
            Person(id: "p4", name: "Forest Whitaker", roleType: "Actor", role: "Colonel Weber"),
            Person(id: "p5", name: "Michael Stuhlbarg", roleType: "Actor", role: "Agent Halpern")
        ]
        var movies = (1...8).map { demoMovie($0, name: ["Horizon", "The Shadows", "Odyssey", "Vertigo", "North", "Atlas", "Echo", "Light"][$0 - 1]) }
        movies[0].people = demoCast
        let resume = [demoMovie(20, type: "Episode", name: "The Return", series: "The Explorers", position: 18_000_000_000),
                      demoMovie(21, name: "The Great Journey", position: 30_000_000_000)]
        model.libraries = [
            UserView(id: "lib-movies", name: "Movies", collectionType: "movies", primaryBlurHash: nil),
            UserView(id: "lib-shows", name: "Shows", collectionType: "tvshows", primaryBlurHash: nil)
        ]
        model.movies = movies
        model.featured = [movies[0], movies[1], movies[2]]
        model.isChoosingFeatured = false
        model.resume = resume
        model.nextUp = [demoMovie(22, type: "Episode", name: "The Crossing", series: "The Explorers")]
        model.latest = movies
        model.remember(movies + resume + model.nextUp)
        seedImages(model: model, items: movies + resume + model.nextUp)
        model.screen = .library

        try render(
            ZStack(alignment: .top) {
                HomeView()
                FloatingNavBar(activeSection: .home)
            }.environment(model),
            size: CGSize(width: 1280, height: 820), name: "home", to: dir
        )
        try render(
            ZStack(alignment: .top) {
                MoviesGridView()
                FloatingNavBar(activeSection: .library("lib-movies"))
            }.environment(model),
            size: CGSize(width: 1280, height: 820), name: "movies", to: dir
        )
        try render(
            MovieDetailView(movie: movies[0])
                .overlay(alignment: .topLeading) { PageBackButton() }
                .environment(model),
            size: CGSize(width: 1280, height: 820), name: "movie", to: dir
        )
        try render(
            ZStack(alignment: .top) {
                SearchView()
                FloatingNavBar(activeSection: .search)
            }.environment(model),
            size: CGSize(width: 1280, height: 820), name: "search", to: dir
        )
        try render(
            ZStack(alignment: .top) {
                DownloadsView()
                FloatingNavBar(activeSection: .downloads)
            }.environment(model),
            size: CGSize(width: 1000, height: 640), name: "downloads", to: dir
        )

        // Player: controls over an image (the video), with tracks and position.
        let controller = PlayerController()
        controller.update(
            position: 1234, duration: 5400, isPaused: true, volume: 70, isMuted: false, speed: 1,
            audioTracks: [TrackItem(id: 1, type: "audio", title: "", language: "fre", isSelected: true, codec: "eac3", channels: 6)],
            subtitleTracks: [TrackItem(id: 2, type: "sub", title: "", language: "eng", isSelected: false)],
            selectedAudioId: 1, selectedSubtitleId: nil
        )
        let backdrop = demoImage(3, size: CGSize(width: 1280, height: 720), title: "")
        try render(
            ZStack {
                Image(nsImage: backdrop).resizable()
                PlayerControlsOverlay(
                    movie: resume[0], controller: controller, isVisible: true, onClose: {}, onToggleFullScreen: {},
                    isOverlayHovered: .constant(false), barHeight: .constant(0), isPopoverOpen: .constant(false)
                )
                VStack { Spacer(); HStack { Spacer(); UpNextCard(episode: model.nextUp[0], secondsLeft: 12, onPlay: {}, onDismiss: {}) }
                    .padding(.trailing, 32).padding(.bottom, 200) }
            }
            .environment(model),
            size: CGSize(width: 1280, height: 720), name: "player", to: dir
        )

        // Player windows: tracks (language page) and options.
        let groups = TrackGrouping.groups([
            TrackItem(id: 1, type: "sub", title: "", language: "eng", isSelected: true),
            TrackItem(id: 2, type: "sub", title: "SDH", language: "eng", isSelected: false, isHearingImpaired: true),
            TrackItem(id: 3, type: "sub", title: "", language: "fre", isSelected: false)
        ], preferred: ["fr"])
        try render(
            TrackPopover(kind: .subtitles, groups: groups, isActive: true, onSelect: { _ in }, onDisable: {})
                .background(Color(white: 0.16)),
            size: CGSize(width: 300, height: 230), name: "check-popover-tracks", to: dir
        )
        try render(
            OptionsPopover(controller: controller, close: {}).background(Color(white: 0.16)),
            size: CGSize(width: 340, height: 220), name: "check-popover-options", to: dir
        )

        // Navigation bar with primary libraries (Films, Séries) + Others menu (Audiobooks, Musique).
        let multiLibModel = AppModel()
        multiLibModel.libraries = [
            UserView(id: "l1", name: "Films", collectionType: "movies", primaryBlurHash: nil),
            UserView(id: "l2", name: "Séries", collectionType: "tvshows", primaryBlurHash: nil),
            UserView(id: "l3", name: "Audiobooks", collectionType: "books", primaryBlurHash: nil),
            UserView(id: "l4", name: "Musique", collectionType: "music", primaryBlurHash: nil)
        ]
        try render(
            ZStack(alignment: .top) {
                Theme.Colors.background
                FloatingNavBar(activeSection: .home)
            }.environment(multiLibModel),
            size: CGSize(width: 1000, height: 120), name: "check-nav-others", to: dir
        )

        // Square grid with 1:1 covers + 2:3 book covers + non-nil BlurHash (verifies zero dark bar and top framing).
        var sq1 = demoMovie(101, type: "Folder", name: "Albert Camus")
        sq1.primaryImageAspectRatio = 1.0
        sq1.primaryBlurHash = "edFYu.Rjf+oLV[00t7oLWVbHofRjWBayf6-;RjRjoLf6IUt7xaWoR*"
        var sq2 = demoMovie(102, type: "Folder", name: "J.K. Rowling")
        sq2.primaryImageAspectRatio = 0.67
        sq2.primaryBlurHash = "dSEoCz%dXk-n~7s.NIV[-h$|t4oJxHNIRnWFRlWYs.WB"
        var sq3 = demoMovie(103, type: "MusicArtist", name: "Abel Selaocoe")
        sq3.primaryImageAspectRatio = 1.0
        sq3.primaryBlurHash = "eLI:{[9aNG9]Nb0LxZj@Ips:E1xExutQWW?FIVof%LW;xaxuIoM{Rj"
        for (idx, item) in [sq1, sq2, sq3].enumerated() {
            let sz = item.primaryImageAspectRatio == 1.0 ? CGSize(width: 500, height: 500) : CGSize(width: 340, height: 500)
            if let url = model.imageURL(item, .primary, height: 500) {
                ImageCache.shared.store(image: demoImage(idx + 1, size: sz, title: item.name), forKey: ImageCache.shared.cacheKey(for: url))
            }
        }
        try render(
            HStack(spacing: 18) {
                ForEach([sq1, sq2, sq3], id: \.id) { item in
                    PosterCard(movie: item, imageHeight: 500, aspectRatio: 1.0).frame(width: 190)
                }
            }
            .padding(24)
            .background(Theme.Colors.background)
            .environment(model),
            size: CGSize(width: 680, height: 280), name: "check-square-grid", to: dir
        )

        // Audiobook player + Chapters popover + Audio Options popover.
        let audiobook = demoMovie(201, type: "AudioBook", name: "La peste")
        let audioCtrl = PlayerController()
        audioCtrl.duration = 28800
        audioCtrl.currentTime = 510
        audioCtrl.isPaused = true
        audioCtrl.chapters = [
            ChapterItem(index: 0, title: "Chapitre 1", timeSeconds: 0),
            ChapterItem(index: 1, title: "Chapitre 2", timeSeconds: 471),
            ChapterItem(index: 2, title: "Chapitre 3", timeSeconds: 2174),
            ChapterItem(index: 3, title: "Chapitre 4", timeSeconds: 2937)
        ]
        try render(
            ZStack {
                Color.black
                PlayerControlsOverlay(
                    movie: audiobook, controller: audioCtrl, isVisible: true, onClose: {}, onToggleFullScreen: {},
                    episodeNavigation: EpisodeNavigation(
                        hasPrevious: true, hasNext: true,
                        previousHelp: "Previous chapter (P)", nextHelp: "Next chapter (N)",
                        onPrevious: {}, onNext: {}
                    ),
                    isOverlayHovered: .constant(false), barHeight: .constant(0), isPopoverOpen: .constant(false)
                )
            }.environment(model),
            size: CGSize(width: 1000, height: 320), name: "check-player-audiobook", to: dir
        )
        try render(
            ChaptersPopover(controller: audioCtrl, close: {}).background(Color(white: 0.14)),
            size: CGSize(width: 320, height: 220), name: "check-popover-chapters", to: dir
        )
        try render(
            OptionsPopover(controller: audioCtrl, isAudio: true, close: {}).background(Color(white: 0.14)),
            size: CGSize(width: 340, height: 150), name: "check-popover-options-audio", to: dir
        )

        // Music player + Queue popover.
        let tracks = [
            demoMovie(301, type: "Audio", name: "Bolero Psicodélico"),
            demoMovie(302, type: "Audio", name: "Mentiras Con Cariño"),
            demoMovie(303, type: "Audio", name: "El Muchacho De Los Ojos Tristes"),
            demoMovie(304, type: "Audio", name: "Hielo Seco")
        ]
        let musicCtrl = PlayerController()
        musicCtrl.duration = 228
        musicCtrl.currentTime = 74
        musicCtrl.isPaused = false
        try render(
            ZStack {
                Color.black
                PlayerControlsOverlay(
                    movie: tracks[1], controller: musicCtrl, isVisible: true, onClose: {}, onToggleFullScreen: {},
                    episodeNavigation: EpisodeNavigation(
                        hasPrevious: true, hasNext: true,
                        previousHelp: "Previous track (P)", nextHelp: "Next track (N)",
                        onPrevious: {}, onNext: {}
                    ),
                    playbackQueue: tracks,
                    isOverlayHovered: .constant(false), barHeight: .constant(0), isPopoverOpen: .constant(false)
                )
            }.environment(model),
            size: CGSize(width: 1000, height: 320), name: "check-player-music", to: dir
        )
        try render(
            QueuePopover(items: tracks, currentItemId: tracks[1].id, onSelect: { _ in }).background(Color(white: 0.14)),
            size: CGSize(width: 340, height: 220), name: "check-popover-queue", to: dir
        )

        // Audio Stream details sheet (FLAC music track with real audio metrics, zero video rows).
        var flacTrack = demoMovie(305, type: "Audio", name: "Tsohle Tsohle")
        flacTrack.container = "flac"
        let flacCtrl = PlayerController()
        flacCtrl.update(
            position: 28, duration: 353, isPaused: false, volume: 80, isMuted: false, speed: 1.0,
            audioTracks: [], subtitleTracks: [], selectedAudioId: nil, selectedSubtitleId: nil,
            videoCodec: "MOTION JPEG", audioCodec: "FLAC (FREE LOSSLESS AUDIO CODEC)",
            audioCodecName: "FLAC", audioSampleRate: 44100, audioChannelCount: 2,
            audioChannels: "stereo", audioFormat: "s16p", audioBitrate: 942_000,
            audioOutput: "coreaudio", videoResolution: "1200 × 1200", cacheDuration: 30.0
        )
        try render(
            ZStack {
                Color.black
                PlayerInfoSheet(movie: flacTrack, controller: flacCtrl)
            },
            size: CGSize(width: 480, height: 420), name: "check-stream-details-audio", to: dir
        )

        // Light mode verification: Home, Movies grid, and Appearance Settings tab.
        try render(
            ZStack(alignment: .top) {
                HomeView()
                FloatingNavBar(activeSection: .home)
            }.environment(model),
            size: CGSize(width: 1280, height: 820), name: "check-home-light", to: dir, scheme: .light
        )
        try render(
            ZStack(alignment: .top) {
                MoviesGridView()
                FloatingNavBar(activeSection: .library("lib-movies"))
            }.environment(model),
            size: CGSize(width: 1280, height: 820), name: "check-movies-light", to: dir, scheme: .light
        )
        try render(
            GeneralSettingsTab().environment(model).frame(width: 720, height: 340),
            size: CGSize(width: 720, height: 340), name: "check-settings-appearance", to: dir, scheme: .light
        )

        // Proposal 1 visual verification: AlbumInlineRow (Music) in Dark mode.
        var demoAlbum = demoMovie(401, type: "MusicAlbum", name: "Boleros Psicodélicos II")
        demoAlbum.productionYear = 2024
        if let url = model.imageURL(demoAlbum, .primary, height: 500) {
            ImageCache.shared.store(
                image: demoImage(4, size: CGSize(width: 500, height: 500), title: "Boleros II"),
                forKey: ImageCache.shared.cacheKey(for: url)
            )
        }
        let albumTracks = [
            demoMovie(402, type: "Audio", name: "Bolero Psicodélico"),
            demoMovie(403, type: "Audio", name: "Mentiras Con Cariño"),
            demoMovie(404, type: "Audio", name: "El Muchacho De Los Ojos Tristes"),
            demoMovie(405, type: "Audio", name: "Hielo Seco"),
            demoMovie(406, type: "Audio", name: "Ojos Claros")
        ]
        try render(
            AlbumInlineRow(album: demoAlbum, tracks: albumTracks)
                .padding(32)
                .background(Theme.Colors.background)
                .environment(model),
            size: CGSize(width: 960, height: 320), name: "check-music-album-row", to: dir
        )

        // Floating MusicMiniBar verification in Dark and Light modes.
        model.musicQueue = albumTracks
        model.previousMusicTrack = albumTracks[0]
        model.nextMusicTrack = albumTracks[2]
        model.musicPlayback = Playback(
            movie: albumTracks[1], url: "http://demo.example.com/Audio/403/stream",
            httpHeader: "", startSeconds: 0, subtitles: [], initialTracks: nil
        )
        model.musicController.duration = 228
        model.musicController.currentTime = 84
        model.musicController.isPaused = false
        if let url = model.imageURL(albumTracks[1], .primary, height: 160) {
            ImageCache.shared.store(
                image: demoImage(4, size: CGSize(width: 160, height: 160), title: ""),
                forKey: ImageCache.shared.cacheKey(for: url)
            )
        }
        try render(
            ZStack(alignment: .bottom) {
                Theme.Colors.background
                MusicMiniBar()
            }.environment(model),
            size: CGSize(width: 960, height: 140), name: "check-music-minibar-dark", to: dir, scheme: .dark
        )
        try render(
            ZStack(alignment: .bottom) {
                Theme.Colors.background
                MusicMiniBar()
            }.environment(model),
            size: CGSize(width: 960, height: 140), name: "check-music-minibar-light", to: dir, scheme: .light
        )
        // Expanded audio player with a real BlurHash (verifies header `<` and bottom dock stay 100% inside window!).
        if var activeMusic = model.musicPlayback {
            var hashedSong = activeMusic.movie
            hashedSong.primaryBlurHash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
            activeMusic = Playback(
                movie: hashedSong, url: activeMusic.url, httpHeader: "",
                startSeconds: activeMusic.startSeconds, subtitles: []
            )
            if let url = model.imageURL(hashedSong, .primary, height: 700) {
                ImageCache.shared.store(
                    image: demoImage(4, size: CGSize(width: 400, height: 400), title: ""),
                    forKey: ImageCache.shared.cacheKey(for: url)
                )
            }
            try render(
                ExpandedMusicPlayerView(playback: activeMusic)
                    .environment(model),
                size: CGSize(width: 1280, height: 800), name: "check-expanded-audio-player", to: dir, scheme: .dark
            )
        }
        // Audiobook chaptered mini-bar render.
        var miniBook = movies[0]
        miniBook.id = "mini-book-1"
        miniBook.name = "La peste"
        miniBook.itemType = "AudioBook"
        model.musicQueue = [miniBook]
        model.musicPlayback = Playback(movie: miniBook, url: "http://127.0.0.1/book", httpHeader: "", startSeconds: 0, subtitles: [])
        model.musicController.duration = 28_000
        model.musicController.currentTime = 500
        model.musicController.chapters = [
            ChapterItem(index: 0, title: "Chapitre 1", timeSeconds: 0),
            ChapterItem(index: 1, title: "Chapitre 2", timeSeconds: 471),
            ChapterItem(index: 2, title: "Chapitre 3", timeSeconds: 2174)
        ]
        try render(
            ZStack(alignment: .bottom) {
                Theme.Colors.background
                MusicMiniBar()
            }.environment(model),
            size: CGSize(width: 960, height: 140), name: "check-audiobook-minibar-dark", to: dir, scheme: .dark
        )
        model.musicController.chapters = []
        model.stopMusic()

        // FilterToolbar with expanded inline search on tight width (verifies zero pill wrapping) + custom library profiles.
        let filterStack = VStack(spacing: 12) {
            FilterToolbar(
                title: "Films",
                totalCount: 128,
                filteredCount: 128,
                sortOption: .constant(.titleAsc),
                watchFilter: .constant(.all),
                selectedGenre: .constant(nil),
                genres: [("Drama", 12), ("Sci-Fi", 8)],
                media: .constant(MediaFilters()),
                mediaChoices: MediaFilters.Choices(items: movies),
                shown: movies,
                hasActiveFilters: false,
                onResetFilters: {},
                search: .constant(""),
                searchPrompt: "Filter…"
            )
            FilterToolbar(
                title: "Films",
                filterProfile: .video,
                totalCount: 128,
                filteredCount: 42,
                sortOption: .constant(.titleAsc),
                watchFilter: .constant(.unwatched),
                selectedGenre: .constant(nil),
                genres: [("Drama", 12), ("Sci-Fi", 8)],
                media: .constant(MediaFilters(decade: 2010, picture: .uhd)),
                mediaChoices: MediaFilters.Choices(items: movies),
                shown: movies,
                hasActiveFilters: true,
                onResetFilters: {},
                search: .constant("Dune"),
                searchPrompt: "Filter…"
            )
            FilterToolbar(
                title: "Audiobooks",
                filterProfile: .audiobooks,
                totalCount: 16,
                filteredCount: 16,
                sortOption: .constant(.titleAsc),
                watchFilter: .constant(.all),
                selectedGenre: .constant(nil),
                genres: [],
                hasActiveFilters: false,
                onResetFilters: {},
                search: .constant("Camus"),
                searchPrompt: "Filter…"
            )
            FilterToolbar(
                title: "Musique",
                filterProfile: .music,
                totalCount: 46,
                filteredCount: 46,
                sortOption: .constant(.titleAsc),
                watchFilter: .constant(.all),
                selectedGenre: .constant(nil),
                genres: [("Jazz", 10), ("Soul", 8)],
                hasActiveFilters: false,
                onResetFilters: {},
                search: .constant("Arc"),
                searchPrompt: "Filter…",
                onMix: {}
            )
        }
        .overlay(alignment: .bottomTrailing) { HoverHintLabel(text: "Surprise me: a title at random among these").padding(20) }
        .background(Theme.Colors.background)
        try render(filterStack, size: CGSize(width: 820, height: 440), name: "check-filterbars-expanded", to: dir, scheme: .dark)

        // Single-file audiobook embedded chapters list render.
        var m4bBook = movies[0]
        m4bBook.id = "book-m4b"
        m4bBook.name = "La peste"
        m4bBook.itemType = "AudioBook"
        m4bBook.userData = UserData(playbackPositionTicks: 24_000_000_000, played: false, playedPercentage: 30)
        let sampleChapters = [
            AudiobookChapter(index: 0, name: "Chapitre 1", startSeconds: 0, durationSeconds: 471),
            AudiobookChapter(index: 1, name: "Chapitre 2", startSeconds: 471, durationSeconds: 1703),
            AudiobookChapter(index: 2, name: "Chapitre 3", startSeconds: 2174, durationSeconds: 763),
            AudiobookChapter(index: 3, name: "Chapitre 4", startSeconds: 2937, durationSeconds: 719)
        ]
        try render(
            VStack(alignment: .leading, spacing: 10) {
                Text("Chapters (4)").font(Theme.Typography.section).foregroundStyle(Theme.Colors.textPrimary)
                AudiobookChapterList(book: m4bBook, chapters: sampleChapters, maxHeight: nil)
            }
            .padding(20)
            .background(Theme.Colors.background)
            .environment(model),
            size: CGSize(width: 640, height: 240), name: "check-audiobook-chapters", to: dir, scheme: .dark
        )

        // Settings > Profiles with a server with two addresses.
        AppPaths.supportDirectoryOverride = FileManager.default.temporaryDirectory.appendingPathComponent("jn-shot-\(UUID().uuidString)")
        defer { AppPaths.supportDirectoryOverride = nil }
        ProfileStore.setStorageDirectory(AppPaths.supportDirectoryOverride)
        defer { ProfileStore.setStorageDirectory(nil) }
        try ProfileStore.saveAll([ServerProfile(
            serverId: "demo", serverName: "Lounge", userId: "demo", userName: "Ana", userAvatarTag: nil,
            addresses: [
                ServerAddress(url: "http://192.0.2.10:8096", label: "Home", priority: 1, isLocal: true),
                ServerAddress(url: "https://jellyfin.example.com", label: "Remote", priority: 2, isLocal: false)
            ],
            isPrimary: true
        )])
        model.refreshProfiles()
        try render(
            ProfilesSettingsTab().environment(model).frame(width: 720, height: 760),
            size: CGSize(width: 720, height: 760), name: "settings-profiles", to: dir
        )
    }

    func testRenderReadmeScreenshots() throws {
        guard let dir = outputDirectory else { throw XCTSkip("RENDER_SCREENSHOTS not set") }
        let model = AppModel()
        try render(
            LoginView().environment(model).frame(width: 900, height: 640).background(Theme.Colors.background),
            size: CGSize(width: 900, height: 640), name: "login", to: dir
        )
        try render(
            PlayerCacheSettingsTab().environment(model).frame(width: 720, height: 620),
            size: CGSize(width: 720, height: 620), name: "settings-player-cache", to: dir
        )
        try render(
            PlaybackSettingsTab().environment(model).frame(width: 720, height: 620),
            size: CGSize(width: 720, height: 620), name: "settings-playback", to: dir
        )
        try render(
            ShortcutsHelpView().frame(width: 520).background(Theme.Colors.background),
            size: CGSize(width: 520, height: 600), name: "shortcuts", to: dir
        )
    }
}
