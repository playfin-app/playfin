import os
import SwiftUI
import XCTest
@testable import Playfin

/// Spotlight, the menu bar and the shortcuts.
@MainActor
final class MacIntegrationTests: AppTestCase {
    /// Keeps what Spotlight would receive.
    private final class FakeIndex: SearchIndex {
        let titles = OSAllocatedUnfairLock<[String: [SpotlightTitle]]>(initialState: [:])
        let fails = OSAllocatedUnfairLock(initialState: false)
        struct Refused: Error {}

        func add(_ new: [SpotlightTitle], to profile: String) async throws {
            if fails.withLock({ $0 }) { throw Refused() }
            titles.withLock { $0[profile, default: []] += new }
        }
        func remove(_ ids: Set<String>, from profile: String) async throws {
            titles.withLock { $0[profile]?.removeAll { ids.contains($0.id) } }
        }
        func remove(profile: String) async throws { titles.withLock { $0[profile] = nil } }
        func removeAll() async throws { titles.withLock { $0 = [:] } }
        func names(_ profile: String) -> [String] { titles.withLock { $0[profile]?.map(\.name) ?? [] } }
    }

    @Sendable private nonisolated static func answer(_ line: String) -> (Int, String)? {
        if line.contains("parentId=lib-movies") {
            return (200, #"{"Items":[{"Id":"m1","Name":"Alien","Type":"Movie","ProductionYear":1979,"Genres":["Horror"]}],"TotalRecordCount":1}"#)
        }
        if line.contains("parentId=lib-shows") {
            return (200, #"{"Items":[{"Id":"s1","Name":"Dark","Type":"Series"}],"TotalRecordCount":1}"#)
        }
        return line.contains("ids=m9") ? (200, #"{"Items":[{"Id":"m9","Name":"Heat","Type":"Movie"}],"TotalRecordCount":1}"#) : nil
    }

    private func signedIn(_ answer: @escaping @Sendable (String) -> (Int, String)? = answer) async throws
        -> (AppModel, FakeIndex, String, OSAllocatedUnfairLock<[String]>) {
        let (model, requests) = try await connectedModel(answer)
        let index = FakeIndex()
        model.searchIndex = index
        let profile = try XCTUnwrap(model.activeProfileKey)
        model.profiles = [ServerProfile(
            serverId: "srv-lib", serverName: "Home", userId: "user-lib", userName: "me", userAvatarTag: nil, addresses: [], isPrimary: true
        )]
        XCTAssertEqual(model.profiles[0].id, profile)
        return (model, index, profile, requests)
    }

    // MARK: Spotlight

    func testTheLibraryIsGivenOnceADay() async throws {
        let (model, index, profile, requests) = try await signedIn()
        await model.updateSpotlight()
        XCTAssertEqual(index.names(profile), ["Alien", "Dark"])
        XCTAssertEqual(index.titles.withLock { $0[profile]?.first?.detail }, "1979 · Horror")
        let count = requests.withLock { $0.count }
        await model.updateSpotlight()
        XCTAssertEqual(requests.withLock { $0.count }, count, "not again the same day")
        await model.updateSpotlight(force: true)
        XCTAssertEqual(index.names(profile), ["Alien", "Dark"], "replaced, not added")
        XCTAssertFalse(requests.withLock { $0.contains { $0.contains("parentId=lib-books") && $0.contains("recursive=true") } }, "not every chapter")

        model.settings.values.spotlight = false
        defer { model.settings.values.spotlight = true }
        model.spotlightChanged(isOn: false)
        await waitUntil { index.names(profile).isEmpty }
        await model.updateSpotlight(force: true)
        XCTAssertEqual(index.names(profile), [])
    }

    /// The server stops in the middle: the titles already there are kept, and it is tried again.
    func testAFailureKeepsTheFormerTitles() async throws {
        let isDown = OSAllocatedUnfairLock(initialState: false)
        let (model, index, profile, _) = try await signedIn { line in
            isDown.withLock { $0 } && line.contains("parentId=lib-shows") ? (500, "") : Self.answer(line)
        }
        await model.updateSpotlight()
        isDown.withLock { $0 = true }
        await model.updateSpotlight(force: true)
        XCTAssertEqual(index.names(profile), ["Alien", "Dark"])

        // Spotlight fails after the removal of the former ones: not considered done until tomorrow.
        isDown.withLock { $0 = false }
        index.fails.withLock { $0 = true }
        await model.updateSpotlight(force: true)
        index.fails.withLock { $0 = false }
        await model.updateSpotlight()
        XCTAssertEqual(index.names(profile).count, 2)

        // Off then on again at once: the removal does not come after.
        model.spotlightChanged(isOn: false)
        await model.updateSpotlight(force: true)
        XCTAssertEqual(index.names(profile).count, 2)
    }

    func testAChosenTitleOpensOnceTheSessionIsReady() async throws {
        let (model, index, profile, _) = try await signedIn()
        let item = SpotlightItem(profile: profile, itemId: "m9")
        XCTAssertEqual(SpotlightItem(identifier: item.identifier), item)
        for broken in ["", "|", "a|", "|b", "a|b|c", "ab"] { XCTAssertNil(SpotlightItem(identifier: broken), broken) }

        model.screen = .loading
        model.openFromSpotlight(item.identifier)
        XCTAssertNil(model.requestedRoute)
        // Shown from its copy, while the address of the server is still being chosen.
        model.screen = .library
        model.isSessionReady = false
        model.openPendingItem()
        XCTAssertNotNil(model.pendingSpotlightItem)
        model.isSessionReady = true
        model.openPendingItem()
        await waitUntil { model.requestedRoute != nil }
        XCTAssertEqual(model.requestedRoute, .movie("m9"))
        XCTAssertEqual(model.movie(id: "m9")?.name, "Heat", "read from the server: it was in no list")

        // A profile that is no longer on this Mac: its titles are forgotten.
        try await index.add([SpotlightTitle(makeItem(id: "x", type: "Movie"))], to: "gone")
        let requests = model.openRequests
        model.openFromSpotlight("gone|x")
        await waitUntil { index.names("gone").isEmpty }
        XCTAssertEqual(index.names("gone"), [])
        XCTAssertEqual(model.openRequests, requests)
        XCTAssertNil(model.pendingSpotlightItem)

        // One that must sign in again: given up, otherwise "Cancel" would bring this screen back for ever.
        model.profiles.append(ServerProfile(
            serverId: "srv-b", serverName: "B", userId: "user-b", userName: "b", userAvatarTag: nil, addresses: [], isPrimary: false
        ))
        model.openFromSpotlight(SpotlightItem(profile: SessionStore.accountKey(serverId: "srv-b", userId: "user-b"), itemId: "x").identifier)
        XCTAssertEqual(model.screen, .login)
        XCTAssertNil(model.pendingSpotlightItem)
    }

    /// Its session turns out to have expired: the title must not come back for the profile that is opened next.
    func testAChosenTitleIsGivenUpWithItsSession() async throws {
        let (model, _, profile, _) = try await signedIn()
        model.screen = .loading
        model.openFromSpotlight(SpotlightItem(profile: profile, itemId: "m9").identifier)
        XCTAssertNotNil(model.pendingSpotlightItem)
        model.fail(JellyfinError.Unauthorized(message: ""), for: try XCTUnwrap(model.client))
        XCTAssertEqual(model.screen, .login)
        XCTAssertNil(model.pendingSpotlightItem)
        model.openFromSpotlight(SpotlightItem(profile: profile, itemId: "m9").identifier)
        XCTAssertNil(model.pendingSpotlightItem, "nobody is signed in")

        let (other, _, _, _) = try await signedIn()
        other.isSessionReady = false
        other.openFromSpotlight(SpotlightItem(profile: profile, itemId: "m9").identifier)
        XCTAssertNotNil(other.pendingSpotlightItem)
        other.logout()
        XCTAssertNil(other.pendingSpotlightItem)
    }

    // MARK: Menu bar

    func testTheMenuBarPlayerIsThereWithTheMusicOnly() async throws {
        let (model, _, _, _) = try await signedIn()
        XCTAssertFalse(model.showsMenuBarPlayer)
        model.showsMenuBarPlayer = false
        XCTAssertTrue(model.settings.values.menuBarPlayer, "nothing plays: this is not the user removing it")
        defer { model.settings.values.menuBarPlayer = true }
        model.playAudioQueue([makeItem(id: "song", type: "Audio")])
        XCTAssertTrue(model.showsMenuBarPlayer)
        model.showsMenuBarPlayer = false
        XCTAssertFalse(model.settings.values.menuBarPlayer)
        XCTAssertNotNil(model.musicPlayback)
    }

    // MARK: Links

    func testLinks() throws {
        func link(_ text: String) throws -> AppLink? { AppLink(try XCTUnwrap(URL(string: text))) }
        XCTAssertEqual(try link("playfin://resume"), .resume)
        XCTAssertEqual(try link("PLAYFIN://PlayPause"), .playPause)
        XCTAssertEqual(try link("playfin://play?title=L%27Arm%C3%A9e%20des%20ombres"), .play(title: "L'Armée des ombres"))
        XCTAssertEqual(try link("playfin://pause?minutes=30"), .pauseLater(minutes: 30))
        for wrong in ["playfin://play", "playfin://play?title=%20", "playfin://pause?minutes=0", "playfin://pause?minutes=x", "playfin://logout", "https://example.com/resume"] {
            XCTAssertNil(try link(wrong), wrong)
        }
        let types = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])
        XCTAssertEqual(types.first?["CFBundleURLSchemes"] as? [String], [AppLink.scheme])
        XCTAssertNotNil(Bundle.main.infoDictionary?["NSLocalNetworkUsageDescription"], "the generated part is still there")
    }

    /// A title deleted from the server does not stay in Spotlight until the next day.
    func testADeletedTitleLeavesSpotlight() async throws {
        let (model, index, profile, _) = try await signedIn { line in
            if line.hasPrefix("DELETE") { return (204, "") }
            return line.contains("ids=m1") ? (200, #"{"Items":[{"Id":"m1","Name":"Alien","Type":"Movie"}]}"#) : Self.answer(line)
        }
        await model.updateSpotlight(force: true)
        XCTAssertEqual(index.names(profile), ["Alien", "Dark"])
        let failure = await model.deleteFromServer(makeItem(id: "m1", type: "Movie"))
        XCTAssertNil(failure)
        await waitUntil { index.names(profile) == ["Dark"] }
        XCTAssertEqual(index.names(profile), ["Dark"])
    }

    func testALinkWaitsForTheSession() async throws {
        let (model, _, _, _) = try await signedIn { line in
            line.contains("searchTerm=") ? (200, #"{"Items":[{"Id":"p","Name":"Heat Man","Type":"Person"},{"Id":"m1","Name":"Dead Heat","Type":"Movie"},"#
                + #"{"Id":"m9","Name":"Héat","Type":"Movie"}],"TotalRecordCount":3}"#) : nil
        }
        model.screen = .loading
        model.nextUp = [makeItem(id: "e2", type: "Episode")]
        model.open(try XCTUnwrap(URL(string: "playfin://resume")))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(model.playback)
        model.screen = .library
        await waitUntil { model.playback != nil }
        XCTAssertEqual(model.playback?.movie.id, "e2")

        model.open(try XCTUnwrap(URL(string: "playfin://pause?minutes=45")))
        XCTAssertEqual(model.sleepTimer.choice, .off, "the player is not there yet")
        let controller = PlayerController()
        model.videoController = controller
        model.open(try XCTUnwrap(URL(string: "playfin://pause?minutes=45")))
        XCTAssertEqual(model.sleepTimer.choice, .minutes(45))
        model.playback = nil

        model.open(try XCTUnwrap(URL(string: "playfin://play?title=heat")))
        await waitUntil { model.playback != nil }
        XCTAssertEqual(model.playback?.movie.id, "m9", "the exact name first")
        model.playback = nil

        // Something else is chosen while the server searches.
        model.open(try XCTUnwrap(URL(string: "playfin://play?title=heat")))
        model.play(makeItem(id: "chosen", type: "Movie"))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(model.playback?.movie.id, "chosen")
        model.playback = nil

        model.screen = .login
        let isOpen = await model.sessionIsOpen()
        XCTAssertFalse(isOpen)
        model.open(try XCTUnwrap(URL(string: "playfin://unknown")))
        XCTAssertNotNil(model.offlineAlertMessage)
    }
}
