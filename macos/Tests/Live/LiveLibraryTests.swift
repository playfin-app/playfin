import XCTest
@testable import Playfin

/// What the real server makes of a deletion, and of the end of an episode. Its files come back at the next `server.sh reset`.
@MainActor
final class LiveLibraryTests: LiveTestCase {
    func testOnlyTheAdministratorDeletes() async throws {
        let (admin, viewer) = (try await model(.admin), try await model(.viewer))
        let client = try XCTUnwrap(admin.client)
        let film = try await item("Plain Film 21", client)
        let mayViewer = await viewer.canDelete(film.id)
        XCTAssertFalse(mayViewer)
        let refusal = await viewer.deleteFromServer(film)
        XCTAssertEqual(refusal, tr("You are not allowed to delete this title from the server."))
        let kept = try await client.itemDetails(itemId: film.id)
        XCTAssertEqual(kept.name, film.name, "still there")

        let mayAdmin = await admin.canDelete(film.id)
        XCTAssertTrue(mayAdmin)
        let failure = await admin.deleteFromServer(film)
        XCTAssertNil(failure)
        do {
            _ = try await client.itemDetails(itemId: film.id)
            XCTFail("still on the server")
        } catch JellyfinError.NotFound {}

        // Neither a library, even for the administrator.
        let before = try await client.userViews()
        let library = try XCTUnwrap(before.first)
        let mayLibrary = await admin.canDelete(library.id)
        XCTAssertFalse(mayLibrary)
        do {
            try await client.deleteItem(itemId: library.id)
            XCTFail("a whole library")
        } catch {}
        let libraries = try await client.userViews()
        XCTAssertTrue(libraries.contains { $0.id == library.id })
    }

    /// By library, with the year: the server itself would look for "1984" in the titles, and gives its artists for any library.
    func testASearchGoesThroughEachLibrary() async throws {
        let model = try await model(.viewer)
        model.libraries = try await XCTUnwrap(model.client).userViews()
        func titles(_ text: String) async -> [String: [String]] {
            guard case .results(let found) = await model.search(text) else { XCTFail("results expected"); return [:] }
            return Dictionary(uniqueKeysWithValues: found.map { ($0.title, $0.items.map(\.name)) })
        }
        for typed in ["1984 bis", "1984 bis 1984", "1984 bis (1984)"] {
            let found = await titles(typed)
            XCTAssertEqual(found, ["Films": ["1984 bis"]], typed)
        }
        let wrongYear = await titles("1984 bis 1985")
        XCTAssertTrue(wrongYear.isEmpty)
        guard case .results(let all) = await model.search("a") else { return XCTFail("results expected") }
        XCTAssertEqual(all.map(\.title), model.libraries.map(\.name).filter { $0 != "Empty" }, "the order of the server")
        for section in all where section.title != "Music" {
            XCTAssertFalse(section.items.contains(where: \.isMusicArtist), section.title)
        }
        XCTAssertFalse(all.first { $0.title == "Series" }?.episodes.isEmpty ?? true)
    }

    func testTheNextEpisodeIsInContinueWatching() async throws {
        let model = try await model(.friend)
        let client = try XCTUnwrap(model.client)
        let show = try await fresh("Les Saisons", client)
        let seasons = try await client.seasons(seriesId: show.id)
        let episodes = try await client.episodes(seriesId: show.id, seasonId: try XCTUnwrap(seasons.first).id)
        await model.reloadHome(client)
        XCTAssertFalse(model.toContinue.contains { $0.seriesId == show.id }, "never watched")

        // Watched to the end, as at the end of a playback.
        model.remember(episodes)
        let playback = Playback(movie: episodes[0], url: "http://localhost", httpHeader: "", startSeconds: 0, subtitles: [])
        model.reportStart(playback, seconds: 0)
        model.reportStopped(playback, seconds: Double(episodes[0].runTimeTicks ?? 0) / ticksPerSecond)
        await waitUntil { model.toContinue.contains { $0.id == episodes[1].id } }
        XCTAssertEqual(model.toContinue.filter { $0.seriesId == show.id }.map(\.id), [episodes[1].id])
        XCTAssertNotNil(model.toContinue.first { $0.id == episodes[1].id }?.userData?.lastPlayedDate, "its place among the others is known")

        // Marked by hand: the one after.
        let second = try await client.itemDetails(itemId: episodes[1].id)
        await model.setWatched(second, watched: true)
        XCTAssertEqual(model.toContinue.filter { $0.seriesId == show.id }.map(\.id), [episodes[2].id])
        XCTAssertEqual(model.toContinue.first?.id, episodes[2].id, "the last one watched")
    }
}
