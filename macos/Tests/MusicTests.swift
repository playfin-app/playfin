import AppKit
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Repeat, mixes, same volume and lyrics.
@MainActor
final class MusicTests: AppTestCase {
    private func song(_ id: String, gain: Float? = nil, albumGain: Float? = nil, album: String? = "album") -> Movie {
        var song = makeItem(id: id, type: "Audio")
        song.normalizationGain = gain
        song.albumNormalizationGain = albumGain
        song.parentId = album
        return song
    }

    private nonisolated static func items(_ ids: [String]) -> String {
        #"{"Items":[\#(ids.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Audio"}"# }.joined(separator: ","))],"TotalRecordCount":\#(ids.count)}"#
    }

    // MARK: Repeat

    func testTheWholeQueueGoesRound() async throws {
        let (model, _) = try await connectedModel { _ in nil }
        defer { model.musicRepeat = .off }
        let songs = [song("a"), song("b"), song("c")]
        model.playAudioQueue(songs, startingAt: 2)
        XCTAssertNil(model.nextMusicTrack)
        XCTAssertEqual(model.previousMusicTrack?.id, "b")
        model.musicPlaybackFinished()
        XCTAssertEqual(model.musicPlayback?.movie.id, "c", "the queue is over")

        model.musicRepeat = .all
        XCTAssertEqual(model.nextMusicTrack?.id, "a", "at once, not only for the next song")
        model.musicPlaybackFinished()
        XCTAssertEqual(model.musicPlayback?.movie.id, "a")
        XCTAssertEqual(model.previousMusicTrack?.id, "c")

        model.musicRepeat = .one
        XCTAssertNil(model.previousMusicTrack)
        XCTAssertTrue(model.replaysMusicTrack)
        model.musicPlaybackFinished()
        XCTAssertEqual(model.musicPlayback?.movie.id, "a")
        model.playNextMusicTrack()
        XCTAssertEqual(model.musicPlayback?.movie.id, "b", "the button still goes to the next one")

        // The choice is kept, but a book is never read again by itself.
        XCTAssertEqual(SettingsStore(dir: AppPaths.supportDirectory.path).load().musicRepeat, "one")
        model.musicRepeat = .all
        model.playAudioQueue([makeItem(id: "part1", type: "AudioBook"), makeItem(id: "part2", type: "AudioBook")], startingAt: 1)
        XCTAssertNil(model.nextMusicTrack)
        XCTAssertFalse(model.replaysMusicTrack)
    }

    /// The sleep timer wins over the repeat.
    func testTheTimerStopsARepeatedSong() async throws {
        let (model, _) = try await connectedModel { _ in nil }
        model.playAudioQueue([song("a"), song("b")])
        model.musicRepeat = .all
        defer { model.musicRepeat = .off }
        model.sleepTimer.start(.end)
        model.musicPlaybackFinished()
        XCTAssertEqual(model.musicPlayback?.movie.id, "a")
    }

    func testTheSameSongIsPlayedAgainWithItsVolume() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jn-song-\(UUID().uuidString).mp4")
        try await TestVideo.make(seconds: 2, sound: true).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = RealPlayer(movie: song("a"))
        defer { player.close() }
        var ends = 0
        player.view.onFinished = { [weak player] in
            ends += 1
            if ends < 3 { player?.view.replay(from: 0) }
        }
        player.play(file, volumeGain: -7.5)
        await waitUntil { ends == 1 }
        XCTAssertEqual(player.view.mpvProperty("volume-gain"), "-7.500000")
        await waitUntil { ends == 3 }
        XCTAssertEqual(ends, 3, "each end is told, and the song starts again")
        await waitUntil { player.view.mpvProperty("pause") == "yes" }
        XCTAssertEqual(player.view.mpvProperty("pause"), "yes", "not started again: it stays at its end")
        XCTAssertEqual(player.told.starts, 1)
    }

    /// The page of a song or of an audiobook that is over: "Play" plays it again, from the beginning.
    func testAnItemThatIsOverIsPlayedAgain() async throws {
        let (model, _) = try await connectedModel { _ in nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jn-song-\(UUID().uuidString).mp4")
        try await TestVideo.make(seconds: 30, sound: true).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = RealPlayer(movie: song("a"))
        defer { player.close() }
        model.play(song("a"))
        XCTAssertNotNil(model.musicPlayback)
        model.musicController.engine = player.view
        player.play(file)
        // Chosen while the file is still opening.
        model.play(song("a"), startSeconds: 28)
        await waitUntil { player.view.mpvProperty("eof-reached") == "yes" && player.view.mpvProperty("pause") == "yes" }
        XCTAssertGreaterThan(Double(player.view.mpvProperty("time-pos")) ?? 0, 27)
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        model.play(song("a"))
        await waitUntil { player.view.mpvProperty("pause") == "no" && player.view.mpvProperty("eof-reached") == "no" }
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")
        XCTAssertLessThan(Double(player.view.mpvProperty("time-pos")) ?? 99, Date().timeIntervalSince(started) + 1)

        // The same with the button of the player.
        player.view.seek(absolute: 29)
        await waitUntil { player.view.mpvProperty("eof-reached") == "yes" && player.view.mpvProperty("pause") == "yes" }
        try await Task.sleep(nanoseconds: 200_000_000)
        model.musicController.togglePlayPause()
        await waitUntil { player.view.mpvProperty("pause") == "no" && player.view.mpvProperty("eof-reached") == "no" }
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")

        // Only paused: it goes on from there.
        player.view.seek(absolute: 12)
        player.view.pause()
        await waitUntil { player.view.mpvProperty("pause") == "yes" && (Double(player.view.mpvProperty("time-pos")) ?? 0) > 11.9 }
        model.play(song("a"))
        await waitUntil { player.view.mpvProperty("pause") == "no" }
        XCTAssertGreaterThan(Double(player.view.mpvProperty("time-pos")) ?? 0, 11.9)
    }

    /// The address is the same: the player must not think that there is nothing to do.
    func testAMixMadeFromTheSongBeingPlayedStartsItAgain() async throws {
        let (model, _) = try await connectedModel { line in
            line.contains("/InstantMix") ? (200, Self.items(["a", "x"])) : nil
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jn-song-\(UUID().uuidString).mp4")
        try await TestVideo.make(seconds: 2, sound: true).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = RealPlayer(movie: song("a"))
        defer { player.close() }
        model.playAudioQueue([song("a", gain: -9, albumGain: -6), song("b", gain: -3, albumGain: -6)])
        model.settings.values.sameVolume = true
        defer { model.settings.values.sameVolume = false }
        model.musicController.engine = player.view
        player.play(file, volumeGain: -6)
        // At its end: mpv is paused there.
        await waitUntil { player.view.mpvProperty("eof-reached") == "yes" && player.view.mpvProperty("pause") == "yes" }
        model.playInstantMix(from: song("a"))
        await waitUntil { model.musicQueue.map(\.id) == ["a", "x"] && player.view.mpvProperty("pause") == "no" }
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")
        XCTAssertLessThan(Double(player.view.mpvProperty("time-pos")) ?? 9, 1.5)
        XCTAssertEqual(model.nextMusicTrack?.id, "x")
        XCTAssertEqual(player.view.mpvProperty("volume-gain"), "0.000000", "the volume of the new queue: this copy has no measure")

        // A bookmark offline, in a part that is not on this Mac: the queue of the music stays.
        model.isServerUnreachable = true
        model.play(Bookmark(id: UUID(), itemId: "p2", seconds: 5, name: "x", createdAt: Date()), of: [makeItem(id: "p2", type: "AudioBook")])
        XCTAssertEqual(model.musicQueue.map(\.id), ["a", "x"])
        XCTAssertNotNil(model.offlineAlertMessage)
        model.musicController.engine = nil
    }

    // MARK: Same volume

    func testTheVolumeOfASong() async throws {
        let (model, _) = try await connectedModel { _ in nil }
        let songs = [song("a", gain: -9, albumGain: -6), song("b", gain: -4, albumGain: -6)]
        let other = song("c", gain: 3, album: "other")
        model.musicQueue = songs
        XCTAssertEqual(model.volumeGain(of: songs[0]), 0, "off")
        model.settings.values.sameVolume = true
        defer { model.settings.values.sameVolume = false }
        XCTAssertEqual(model.volumeGain(of: songs[0]), -6, "an album keeps its differences")
        model.musicQueue = songs + [other]
        XCTAssertEqual(model.volumeGain(of: songs[0]), -9)
        XCTAssertEqual(model.volumeGain(of: other), 0, "never louder than it was made")
        XCTAssertEqual(model.volumeGain(of: makeItem(id: "book", type: "AudioBook")), 0)
        model.playAudioQueue(songs + [other])
        XCTAssertEqual(model.musicPlayback?.volumeGain, -9)
    }

    // MARK: Mix

    func testAMixIsPlayedUnlessSomethingElseStarted() async throws {
        let (model, requests) = try await connectedModel { line in
            line.contains("/InstantMix") ? (200, Self.items(line.contains("/none/") ? [] : ["a", "x", "y"])) : nil
        }
        model.playInstantMix(from: song("a"))
        await waitUntil { model.musicPlayback != nil }
        XCTAssertEqual(model.musicQueue.map(\.id), ["a", "x", "y"])
        XCTAssertEqual(model.musicPlayback?.movie.id, "a")
        XCTAssertTrue(requests.withLock { $0.contains { $0.hasPrefix("GET /Items/a/InstantMix") } })

        model.playInstantMix(from: song("none"))
        await waitUntil { model.offlineAlertMessage != nil }
        XCTAssertNotNil(model.offlineAlertMessage)
        XCTAssertEqual(model.musicPlayback?.movie.id, "a", "what was playing goes on")

        model.offlineAlertMessage = nil
        model.playInstantMix(from: song("b"))
        model.playAudioQueue([song("chosen")])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(model.musicPlayback?.movie.id, "chosen")

        model.isServerUnreachable = true
        model.playInstantMix(from: song("b"))
        XCTAssertNotNil(model.offlineAlertMessage)
    }

    func testSameVolumeSaysWhatItDoes() throws {
        XCTAssertEqual(SameVolumeText.detail(gain: nil), "Your server has not measured this song: it stays as it is.")
        XCTAssertTrue(SameVolumeText.detail(gain: -8).contains("8.0 dB"))
        XCTAssertTrue(SameVolumeText.detail(gain: -8, locale: Locale(identifier: "fr_FR")).contains("8,0 dB"))
        XCTAssertTrue(SameVolumeText.detail(gain: 0).contains("stays as it is"))

        // What is said is what is done, alone as with its album.
        let model = AppModel()
        let onlyAlbum = [song("a", albumGain: -6), song("b", albumGain: -6)]
        XCTAssertNil(model.measuredGain(of: onlyAlbum[0]), "played alone, the measure of its album does not count")
        model.musicQueue = onlyAlbum
        XCTAssertEqual(try XCTUnwrap(model.measuredGain(of: onlyAlbum[0])), -6, accuracy: 0.01)
        var album = makeItem(id: "album", type: "MusicAlbum")
        album.normalizationGain = -5
        model.remember([album])
        model.musicQueue = [song("a"), song("b")]
        XCTAssertEqual(try XCTUnwrap(model.measuredGain(of: song("a"))), -5, accuracy: 0.01, "an older server gives it with the album")
        model.musicQueue = []
    }

    /// The button of a music library: every artist, or the genre chosen in its filters.
    func testTheMixOfAWholeLibrary() async throws {
        let (model, requests) = try await connectedModel { line in
            line.contains("sortBy=Random") ? (200, Self.items(line.contains("genres=Empty") ? [] : ["a", "b"])) : nil
        }
        model.playLibraryMix(libraryId: "music", genre: nil)
        await waitUntil { model.musicPlayback != nil }
        XCTAssertEqual(model.musicQueue.map(\.id), ["a", "b"])
        XCTAssertTrue(requests.withLock { $0.contains { $0.contains("parentId=music") && $0.contains("recursive=true") && !$0.contains("genres=") } })
        model.playLibraryMix(libraryId: "music", genre: "Empty")
        await waitUntil { model.offlineAlertMessage != nil }
        XCTAssertEqual(model.offlineAlertMessage, "There are no songs here.")
        XCTAssertEqual(model.musicPlayback?.movie.id, "a", "what was playing goes on")
    }

    // MARK: Lyrics

    func testLyricsAreReadOnce() async throws {
        let (model, requests) = try await connectedModel { line in
            guard line.contains("/Lyrics") else { return nil }
            if line.contains("/broken/") { return (500, "") }
            return line.contains("/none/") ? (404, "") : (200, #"{"Lyrics":[{"Text":"One","Start":10000000},{"Text":"Two","Start":30000000}]}"#)
        }
        for _ in 0..<2 {
            let lines = await model.lyrics(of: song("a"))
            XCTAssertEqual(lines?.map(\.text), ["One", "Two"])
            XCTAssertEqual(lines?.last?.startSeconds, 3)
        }
        XCTAssertEqual(requests.withLock { $0.filter { $0.contains("/Lyrics") }.count }, 1)
        let none = await model.lyrics(of: song("none"))
        XCTAssertEqual(none, [])
        let broken = await model.lyrics(of: song("broken"))
        XCTAssertNil(broken, "asked again the next time")
        model.reset()
        XCTAssertTrue(model.lyricsCache.isEmpty)
    }
}
