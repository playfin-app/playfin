import XCTest
@testable import Playfin

/// Real downloads, through a network that the test holds.
@MainActor
final class LiveDownloadTests: LiveTestCase {
    private func state(_ model: AppModel, _ id: String) -> DownloadState? {
        model.downloads.refresh()
        return model.downloads.info(for: id)?.state
    }

    /// Cut in the middle, then plugged in again: it goes on from there, and the film plays without any server.
    func testADownloadGoesOnAfterACut() async throws {
        let cable = try cable()
        let model = try await model(.admin, through: cable)
        let film = try await fresh("Plain Film 08", XCTUnwrap(model.client))
        cable.speed = 1_500_000
        model.downloads.download([film])
        await waitUntil(20) { self.state(model, film.id) != nil && (model.downloads.info(for: film.id)?.downloadedBytes ?? 0) > 1_500_000 }
        let (before, size) = (model.downloads.info(for: film.id)?.downloadedBytes ?? 0, model.downloads.info(for: film.id)?.totalBytes ?? 0)
        XCTAssertGreaterThan(before, 1_500_000)
        XCTAssertLessThan(before, size, "still going")
        cable.cut()
        try await Task.sleep(for: .seconds(2))
        XCTAssertNotEqual(state(model, film.id), .completed)
        let received = cable.received
        cable.plugBack()
        cable.speed = nil
        await waitUntil(40) { [.completed, .failed].contains(self.state(model, film.id)) }
        XCTAssertEqual(state(model, film.id), .completed, model.downloads.info(for: film.id)?.error ?? "")
        XCTAssertLessThan(cable.received - received, Int(size), "not from the beginning again")
        let file = try XCTUnwrap(model.downloads.localFile(for: film.id))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int, Int(size))

        cable.cut()
        model.isServerUnreachable = true
        let live = LivePlayer(model, film)
        defer { live.close() }
        model.play(film, fromStart: true)
        await waitUntil(15) { live.controller.isVideoShown }
        live.controller.seek(absolute: 300)
        await waitUntil { live.seconds > 300.5 }
        XCTAssertGreaterThan(live.seconds, 300.5, "the whole film is there")
        XCTAssertEqual(model.playback?.isStreamed, false)
    }

    func testAPausedDownload() async throws {
        let cable = try cable()
        let model = try await model(.admin, through: cable)
        let film = try await fresh("Plain Film 09", XCTUnwrap(model.client))
        cable.speed = 1_000_000
        model.downloads.download([film])
        await waitUntil(20) { self.state(model, film.id) == .downloading && (model.downloads.info(for: film.id)?.downloadedBytes ?? 0) > 500_000 }
        model.downloads.pause(film.id)
        await waitUntil { self.state(model, film.id) == .paused }
        XCTAssertEqual(state(model, film.id), .paused)
        try await Task.sleep(for: .milliseconds(500))
        let paused = cable.received
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(cable.received - paused, 50_000, "nothing comes any more")
        cable.speed = nil
        model.downloads.resume(film.id)
        await waitUntil(30) { self.state(model, film.id) == .completed }
        XCTAssertEqual(state(model, film.id), .completed)
    }

    /// Someone deletes the film on the server while it is being downloaded.
    func testAFileDeletedMeanwhile() async throws {
        let cable = try cable()
        let model = try await model(.admin, through: cable)
        let client = try XCTUnwrap(model.client)
        let film = try await fresh("Plain Film 23", client)
        cable.speed = 800_000
        model.downloads.download([film])
        await waitUntil(20) { (model.downloads.info(for: film.id)?.downloadedBytes ?? 0) > 500_000 }
        let code = try await ask("DELETE", "/Items/\(film.id)", as: client)
        XCTAssertEqual(code, 204)
        cable.cut()
        try await Task.sleep(for: .milliseconds(500))
        cable.plugBack()
        cable.speed = nil
        await waitUntil(60) { [.completed, .failed].contains(self.state(model, film.id)) }
        XCTAssertEqual(state(model, film.id), .failed, "said, and not tried for ever")
        XCTAssertNotNil(model.downloads.info(for: film.id)?.error)
        XCTAssertNil(model.downloads.localFile(for: film.id))
        await model.downloads.manager?.remove(itemId: film.id)
        let left = FileManager.default.enumerator(at: DownloadsModel.defaultRoot(), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        XCTAssertEqual(left.filter { $0.path.contains("Plain Film 23") && !$0.hasDirectoryPath }.map(\.lastPathComponent), [], "nothing left behind")
    }

    func testAnAccountThatMayNotDownload() async throws {
        let model = try await model(.viewer)
        let film = try await item("Plain Film 10", XCTUnwrap(model.client))
        await waitUntil { !model.downloads.canDownload }
        XCTAssertFalse(model.downloads.canDownload, "the button is not offered")
        model.downloads.download([film])
        await waitUntil(40) { [.completed, .failed].contains(self.state(model, film.id)) }
        XCTAssertNotEqual(state(model, film.id), .completed)
    }
}
