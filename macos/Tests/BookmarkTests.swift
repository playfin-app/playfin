import XCTest
@testable import Playfin

@MainActor
final class BookmarkTests: AppTestCase {
    private lazy var folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jn-marks-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    func testBookmarksAreKeptForEachProfile() throws {
        let marks = BookmarksModel()
        marks.add(itemId: "book", seconds: 5, name: "No profile")
        XCTAssertTrue(marks.all.isEmpty)

        marks.open(profile: "server/../../ozgur", in: folder)
        XCTAssertNotNil(marks.add(itemId: "part2", seconds: 10, name: "Later"))
        XCTAssertNotNil(marks.add(itemId: "part1", seconds: 90, name: "Second"))
        XCTAssertNotNil(marks.add(itemId: "part1", seconds: 30, name: "First"))
        XCTAssertNil(marks.add(itemId: "part1", seconds: 31, name: "Same place"))
        XCTAssertNil(marks.add(itemId: "part1", seconds: .nan, name: "Nowhere"))
        XCTAssertEqual(marks.of(["part1", "part2"]).map(\.name), ["First", "Second", "Later"], "in the order of the book")

        let first = try XCTUnwrap(marks.of(["part1"]).first)
        marks.rename(first.id, to: "  The storm ")
        marks.rename(first.id, to: "   ")
        marks.remove(try XCTUnwrap(marks.of(["part2"]).first).id)

        marks.open(profile: "someone", in: folder)
        XCTAssertTrue(marks.all.isEmpty, "not those of another profile")
        marks.close()
        marks.open(profile: "server/../../ozgur", in: folder)
        XCTAssertEqual(marks.of(["part1", "part2"]).map(\.name), ["The storm", "Second"])
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".json") }, ["bookmarks/server-------ozgur.json"], "never outside the folder")
    }

    func testADamagedFileIsKeptAside() throws {
        let marks = BookmarksModel()
        marks.open(profile: "a", in: folder)
        marks.add(itemId: "book", seconds: 5, name: "One")
        marks.close()
        let file = folder.appendingPathComponent("bookmarks/a.json")
        try Data("{broken".utf8).write(to: file)
        marks.open(profile: "a", in: folder)
        XCTAssertTrue(marks.all.isEmpty)
        XCTAssertTrue(marks.wasDamaged, "said to the user")
        XCTAssertNotNil(marks.add(itemId: "book", seconds: 5, name: "Two"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("bookmarks").path)
        XCTAssertEqual(kept.filter { $0.contains(".damaged") }.count, 1)

        // There, but it cannot be read: nothing is saved in its place.
        marks.close()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        marks.open(profile: "a", in: folder)
        XCTAssertNil(marks.add(itemId: "book", seconds: 90, name: "Three"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        marks.close()
        marks.open(profile: "a", in: folder)
        XCTAssertEqual(marks.all.map(\.name), ["Two"])
    }

    func testABookmarkHasTheNameOfItsChapterAndOpensItsPart() async throws {
        let (model, _) = try await connectedModel { _ in nil }
        model.bookmarks.open(profile: "a", in: folder)
        let parts = [makeItem(id: "part1", type: "AudioBook"), makeItem(id: "part2", type: "AudioBook")]
        model.addBookmark()
        XCTAssertTrue(model.bookmarks.all.isEmpty, "nothing is being played")

        model.playAudioQueue(parts)
        let controller = model.musicController
        controller.duration = 1000
        controller.currentTime = 42
        model.addBookmark()
        controller.chapters = [ChapterItem(index: 0, title: "One", timeSeconds: 0), ChapterItem(index: 1, title: "Two", timeSeconds: 100)]
        controller.currentTime = 150
        model.addBookmark()
        XCTAssertEqual(model.bookmarks.of(["part1"]).map(\.name), ["part1", "Two"])

        model.stopMusic()
        model.musicQueue = []
        model.bookmarks.add(itemId: "part2", seconds: 77, name: "Here")
        model.play(try XCTUnwrap(model.bookmarks.of(["part2"]).first), of: parts)
        XCTAssertEqual(model.musicPlayback?.movie.id, "part2")
        XCTAssertEqual(model.musicPlayback?.startSeconds, 77)
        XCTAssertEqual(model.musicQueue.map(\.id), ["part1", "part2"])
        XCTAssertEqual(model.playedBookParts.map(\.id), ["part1", "part2"])
        model.playAudioQueue([makeItem(id: "song", type: "Audio")])
        controller.currentTime = 10
        model.addBookmark()
        XCTAssertEqual(model.bookmarks.all.count, 3, "not for songs")
    }
}
