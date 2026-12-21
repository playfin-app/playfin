import SwiftUI
import Network
import os
import XCTest
@testable import Playfin

/// What gets played, from the server or from disk.
final class PlaybackTests: AppTestCase {
    @MainActor
    func testAudioBooksStreamFromTheAudioEndpoint() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let server = try await MockHttpServer.start(statusCode: 200, responseBody: "{}")
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        model.play(makeItem(id: "book-1", type: "AudioBook"))
        XCTAssertTrue(try XCTUnwrap(model.playback).url.contains("/Audio/book-1/stream"))

        model.playback = nil
        model.play(makeItem(id: "film-1", type: "Movie"))
        XCTAssertTrue(try XCTUnwrap(model.playback).url.contains("/Videos/film-1/stream"))
    }

    func testPlaybackChooserPicksInProgressThenFirstUnwatchedThenFirst() {
        func ep(_ id: String, played: Bool, position: Int64 = 0) -> Movie {
            var m = tinyMovie(id, name: id)
            m.userData = UserData(playbackPositionTicks: position, played: played, playedPercentage: nil)
            return m
        }
        let list = [ep("e1", played: true), ep("e2", played: false), ep("e3", played: false, position: 600_000_000)]
        XCTAssertEqual(PlaybackChooser.next(from: list)?.id, "e3", "the episode in progress first")
        XCTAssertEqual(PlaybackChooser.next(from: Array(list.prefix(2)))?.id, "e2", "otherwise the first unwatched")
        XCTAssertEqual(PlaybackChooser.next(from: [ep("e1", played: true)])?.id, "e1", "everything watched: start over")
        XCTAssertNil(PlaybackChooser.next(from: []))
    }

    /// A single "play" behaviour for all types: series, folder/author, audiobook, movie.
    @MainActor
    func testPlayWorksForSeriesFoldersAudiobooksAndMovies() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-play-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("/Shows/serie-1/Episodes") {
                return (200, #"{"Items":[{"Id":"ep-1","Name":"E1","Type":"Episode","UserData":{"PlaybackPositionTicks":0,"Played":true}},{"Id":"ep-2","Name":"E2","Type":"Episode","UserData":{"PlaybackPositionTicks":0,"Played":false}}],"TotalRecordCount":2}"#)
            }
            if line.contains("parentId=author-1") {
                return (200, #"{"Items":[{"Id":"book-1","Name":"Livre","Type":"AudioBook"}],"TotalRecordCount":1}"#)
            }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: tempDir)

        func item(_ id: String, _ type: String) -> Movie {
            var m = tinyMovie(id, name: id)
            m.itemType = type
            return m
        }
        func waitForPlayback(_ id: String) async {
            for _ in 0..<100 where model.playback?.movie.id != id { try? await Task.sleep(nanoseconds: 50_000_000) }
        }

        model.play(item("serie-1", "Series"))
        await waitForPlayback("ep-2")
        XCTAssertEqual(model.playback?.movie.id, "ep-2", "the series resumes at the first unwatched episode")

        model.playback = nil
        model.play(item("author-1", "Folder"))
        await waitForPlayback("book-1")
        XCTAssertEqual(model.playback?.movie.id, "book-1", "a folder or an author plays its first book")
        XCTAssertTrue(model.playback?.url.contains("/Audio/") ?? false, "livre audio : flux audio")

        model.playback = nil
        model.play(item("movie-1", "Movie"))
        XCTAssertEqual(model.playback?.movie.id, "movie-1", "a movie starts right away")

        model.playback = nil
        model.play(item("empty-1", "Folder"))
        for _ in 0..<100 where model.offlineAlertMessage == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNil(model.playback)
        XCTAssertNotNil(model.offlineAlertMessage, "empty folder: a clear message, not silence")
    }

    @MainActor
    func testMusicAlbumPopulatesQueueAndNavigatesTracks() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("parentId=album-1") {
                return (200, #"{"Items":[{"Id":"t1","Name":"Track 1","Type":"Audio"},{"Id":"t2","Name":"Track 2","Type":"Audio"},{"Id":"t3","Name":"Track 3","Type":"Audio"}],"TotalRecordCount":3}"#)
            }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: tempDir)

        let tracks = await model.children(of: "album-1")
        XCTAssertEqual(tracks.map(\.id), ["t1", "t2", "t3"])

        model.play(tracks[1])
        XCTAssertEqual(model.playback?.movie.id, "t2")
        XCTAssertEqual(model.playbackQueue.map(\.id), ["t1", "t2", "t3"])
        XCTAssertEqual(model.previousEpisode?.id, "t1")
        XCTAssertEqual(model.upNext?.id, "t3")

        model.playUpNext()
        XCTAssertEqual(model.playback?.movie.id, "t3")
        XCTAssertNil(model.upNext)
        XCTAssertEqual(model.previousEpisode?.id, "t2")

        model.playPreviousEpisode()
        XCTAssertEqual(model.playback?.movie.id, "t2")

        model.playQueueItem(tracks[0])
        XCTAssertEqual(model.playback?.movie.id, "t1")
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "t2", "finishing a music track auto-advances the queue")
    }

    @MainActor
    func testChapterNavigationInPlayerController() {
        let controller = PlayerController()
        controller.duration = 3600
        controller.chapters = [
            ChapterItem(index: 0, title: "Chapitre 1", timeSeconds: 0),
            ChapterItem(index: 1, title: "Chapitre 2", timeSeconds: 471),
            ChapterItem(index: 2, title: "Chapitre 3", timeSeconds: 1200)
        ]
        controller.currentTime = 10
        XCTAssertEqual(controller.currentChapterIndex, 0)
        XCTAssertFalse(controller.hasPreviousChapter)
        XCTAssertTrue(controller.hasNextChapter)

        controller.nextChapter()
        XCTAssertEqual(controller.currentChapterIndex, 1)
        XCTAssertEqual(controller.currentTime, 471)
        XCTAssertTrue(controller.hasPreviousChapter)
        XCTAssertTrue(controller.hasNextChapter)

        controller.nextChapter()
        XCTAssertEqual(controller.currentChapterIndex, 2)
        XCTAssertFalse(controller.hasNextChapter)

        controller.previousChapter()
        XCTAssertEqual(controller.currentChapterIndex, 1)
    }

    @MainActor
    func testAudioStreamDetailsFormatting() {
        XCTAssertEqual(PlayerInfoSheet.cleanAudioCodec(name: "flac", fallback: "FLAC (FREE LOSSLESS AUDIO CODEC)"), "FLAC (Lossless)")
        XCTAssertEqual(PlayerInfoSheet.cleanAudioCodec(name: "", fallback: "FLAC (FREE LOSSLESS AUDIO CODEC)"), "FLAC (Lossless)")
        XCTAssertEqual(PlayerInfoSheet.cleanAudioCodec(name: "aac", fallback: ""), "AAC")
        XCTAssertEqual(PlayerInfoSheet.cleanAudioCodec(name: "eac3", fallback: ""), "Dolby Digital+ (E-AC-3)")
        XCTAssertEqual(PlayerInfoSheet.formatSampleRate(44100), "44.1 kHz")
        XCTAssertEqual(PlayerInfoSheet.formatSampleRate(48000), "48 kHz")
        XCTAssertEqual(PlayerInfoSheet.formatSampleRate(96000), "96 kHz")
        XCTAssertEqual(PlayerInfoSheet.formatBitrate(942_000), "942 kbps")
        XCTAssertEqual(PlayerInfoSheet.formatBitrate(1_411_200), "1.41 Mbps")
        XCTAssertEqual(PlayerInfoSheet.formatChannels(layout: "stereo", count: 2), "Stereo (2 ch)")
        XCTAssertEqual(PlayerInfoSheet.formatSampleFormat("s16p"), "16-bit PCM")
        XCTAssertEqual(PlayerInfoSheet.formatSampleFormat("floatp"), "32-bit float")
        XCTAssertEqual(PlayerInfoSheet.formatAudioOutput("coreaudio"), "macOS CoreAudio")
    }

    func testAudiobookGroupingReturnsBooksNeverChapters() {
        func book(_ id: String, name: String, type: String = "AudioBook", hours: Double? = nil) -> Movie {
            var m = tinyMovie(id, name: name)
            m.itemType = type
            m.runTimeTicks = hours.map { Int64($0 * 3600 * 10_000_000) }
            return m
        }

        // 1. Author folder containing book folders -> returns the book folders, never chapters inside them.
        let tolkien = book("a1", name: "J.R.R. Tolkien", type: "Folder")
        let rotk = book("b1", name: "Le retour du Roi", type: "Folder")
        let ttt = book("b2", name: "Les Deux Tours", type: "Folder")
        XCTAssertEqual(AudiobookGrouping.books(inside: tolkien, children: [rotk, ttt]).map(\.id), ["b1", "b2"])

        // 2. Author folder containing a single .m4b book -> returns the book itself.
        let camus = book("a2", name: "Albert Camus", type: "Folder")
        let peste = book("b3", name: "La peste", hours: 8.5)
        XCTAssertEqual(AudiobookGrouping.books(inside: camus, children: [peste]).map(\.id), ["b3"])

        // 3. Flat book folder containing numbered chapter MP3s -> stays collapsed on the book folder.
        let robots = book("b4", name: "Les Robots", type: "Folder")
        let chapters = [
            book("c0", name: "0 - Préface", hours: 0.2),
            book("c1", name: "1 - Le robot AL76", hours: 0.5),
            book("c2", name: "2 - Victoire", hours: 0.4)
        ]
        XCTAssertEqual(AudiobookGrouping.books(inside: robots, children: chapters).map(\.id), ["b4"])

        // 4. Flat book folder with trailing chapter numbers -> stays collapsed on the book folder.
        let flatRotk = book("b5", name: "Le retour du Roi", type: "Folder")
        let numbered = [
            book("r1", name: "Le retour du Roi - 063", hours: 0.3),
            book("r2", name: "Le retour du Roi - 064", hours: 0.3)
        ]
        XCTAssertEqual(AudiobookGrouping.books(inside: flatRotk, children: numbered).map(\.id), ["b5"])

        // 5. Author folder with multiple standalone full-length .m4b books -> returns both books.
        let etranger = book("b6", name: "L'Étranger", hours: 4.0)
        XCTAssertEqual(AudiobookGrouping.books(inside: camus, children: [peste, etranger]).map(\.id), ["b3", "b6"])
    }

    func testAppThemeAppearanceMapping() {
        XCTAssertNil(AppTheme.system.nsAppearance, "System theme clears NSApp.appearance override")
        XCTAssertEqual(AppTheme.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppTheme.dark.nsAppearance?.name, .darkAqua)
    }

    /// End-to-end download with a fake server (without byte ranges: one connection), then playback
    /// from disk, including offline, and playback report kept for later.
    @MainActor
    func testDownloadedItemsPlayFromDiskEvenOffline() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("/Download") { return (200, String(repeating: "x", count: 4096)) }
            if line.contains("/Users/Me") { return (200, #"{"Policy":{"EnableContentDownloading":true}}"#) }
            return (404, "")
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: tempDir)
        let session = try XCTUnwrap(model.client?.sessionInfo())
        model.downloads.open(client: try XCTUnwrap(model.client), session: session, serverName: "Lounge", settings: defaultSettings())
        defer { model.downloads.close() }

        var movie = tinyMovie("dl-1", name: "Downloaded movie")
        movie.container = "mp4"
        model.remember([movie])
        model.downloads.download([movie])
        for _ in 0..<200 where !model.downloads.downloadedIds.contains("dl-1") {
            try await Task.sleep(nanoseconds: 25_000_000)
            model.downloads.refresh()
        }
        XCTAssertTrue(model.downloads.downloadedIds.contains("dl-1"), "\(model.downloads.items)")
        let path = try XCTUnwrap(model.downloads.localFile(for: "dl-1"))
        XCTAssertTrue(path.hasSuffix("Lounge/Movies/Downloaded movie.mp4"), path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)).count, 4096)

        // Offline: the downloaded item still plays, from the file.
        model.isServerUnreachable = true
        model.play(movie)
        XCTAssertEqual(model.playback?.url, path)
        XCTAssertEqual(model.playback?.httpHeader, "")

        // The stop report made offline is kept for when the server is back.
        model.reportStopped(movie, seconds: 30)
        XCTAssertEqual(model.downloads.manager?.pendingReportCount(), 1)

        // An item that is not downloaded does not play offline: clear message.
        model.playback = nil
        model.play(tinyMovie("other", name: "Other"))
        XCTAssertNil(model.playback)
        XCTAssertNotNil(model.offlineAlertMessage)

        model.downloads.remove("dl-1")
        for _ in 0..<100 where FileManager.default.fileExists(atPath: path) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "deleting the download erases the file")
    }
}
