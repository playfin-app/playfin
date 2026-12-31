import os
import XCTest
@testable import Playfin

/// Items with several files (4K and 1080p, extended cut…).
final class VersionTests: AppTestCase {
    private static let sources = #"""
    {"Items":[{"Id":"film","MediaSources":[
      {"Id":"uhd","Name":"2160p","Container":"mkv","Size":48000000000,"MediaStreams":[
        {"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"VideoRangeType":"HDR10"},{"Type":"Audio","Codec":"truehd","Language":"eng"}]},
      {"Id":"hd","Container":"mkv","Size":8000000000,"MediaStreams":[
        {"Type":"Video","Codec":"h264","Width":1920,"Height":1080},{"Type":"Audio","Codec":"aac","Language":"fre"}]}]}]}
    """#

    @MainActor
    private func makeModel() async throws -> (AppModel, OSAllocatedUnfairLock<[String]>, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            requests.withLock { $0.append(request) }
            let line = request.components(separatedBy: "\r\n").first ?? ""
            return line.contains("fields=MediaSources") ? (200, Self.sources) : (200, #"{"Items":[]}"#)
        })
        return (makeLibraryModel(server: server, tempDir: tempDir), requests, {
            server.stop()
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    @MainActor
    private func waitFor(_ requests: OSAllocatedUnfairLock<[String]>, _ match: @escaping @Sendable (String) -> Bool) async -> String? {
        for _ in 0..<200 {
            if let found = requests.withLock({ $0.first(where: match) }) { return found }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    @MainActor
    func testTheTextsHelpToChoose() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        let versions = await model.mediaVersions(for: "film")
        XCTAssertEqual(versions.map(\.id), ["uhd", "hd"])
        XCTAssertEqual(VersionText.title(versions[0], position: 0), "2160p")
        XCTAssertEqual(VersionText.title(versions[1], position: 1), VersionText.resolution(versions[1]), "no name: the resolution")
        let details = VersionText.details(versions[0])
        for part in ["HDR10", "HEVC", "48"] { XCTAssertTrue(details.contains(part), details) }
    }

    @MainActor
    func testTheChosenFileIsPlayedReportedAndDescribed() async throws {
        let (model, requests, stop) = try await makeModel()
        defer { stop() }
        let film = makeItem(id: "film", type: "Movie")
        let defaultInfo = await model.mediaInfo(for: "film")
        XCTAssertEqual(defaultInfo?.videoCodec, "hevc")
        let chosenInfo = await model.mediaInfo(for: "film", versionId: "hd")
        XCTAssertEqual(chosenInfo?.audio.first?.language, "fre")

        model.play(film, version: "hd")
        let playback = try XCTUnwrap(model.playback)
        XCTAssertTrue(playback.url.hasSuffix("mediaSourceId=hd"), playback.url)
        model.reportStart(playback, seconds: 12)
        let report = await waitFor(requests) { $0.hasPrefix("POST /Sessions/Playing ") }
        XCTAssertTrue(try XCTUnwrap(report).contains(#""MediaSourceId":"hd""#), report ?? "")
        let segments = await waitFor(requests) { $0.hasPrefix("GET /MediaSegments/hd") }
        XCTAssertNotNil(segments, "the intro of this file, not of the other")
    }

    /// "Continue watching" does not go through the page: it must resume the same file.
    @MainActor
    func testTheChoiceIsRememberedForTheNextPlayback() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        let film = makeItem(id: "film", type: "Movie")
        model.play(film)
        XCTAssertNil(model.playback?.versionId)
        XCTAssertFalse(try XCTUnwrap(model.playback).url.contains("mediaSourceId"))

        VersionMemory.save("hd", itemId: "film", account: model.account)
        model.play(film)
        XCTAssertEqual(model.playback?.versionId, "hd")
        XCTAssertEqual(model.playedVersion(of: "film", chosen: "uhd"), "uhd", "the page wins")
        model.play(makeItem(id: "other", type: "Movie"))
        XCTAssertNil(model.playback?.versionId, "the choice of another item does not count")

        VersionMemory.save("uhd", itemId: "film", account: "server:someone-else")
        XCTAssertEqual(model.playedVersion(of: "film", chosen: nil), "hd", "each profile has its own choice")
        VersionMemory.save(nil, itemId: "film", account: model.account)
        XCTAssertNil(model.playedVersion(of: "film", chosen: nil))
    }

    @MainActor
    func testARememberedFileDeletedFromTheServerIsForgotten() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        VersionMemory.save("deleted", itemId: "film", account: model.account)
        _ = await model.mediaVersions(for: "film")
        XCTAssertNil(VersionMemory.load(itemId: "film", account: model.account))
        VersionMemory.save("hd", itemId: "film", account: model.account)
        model.mediaVersionsCache = [:]
        _ = await model.mediaVersions(for: "film")
        XCTAssertEqual(VersionMemory.load(itemId: "film", account: model.account), "hd")
    }
}
