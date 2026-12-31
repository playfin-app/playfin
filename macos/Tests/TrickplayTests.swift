import AppKit
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Pictures above the seek bar.
final class TrickplayTests: AppTestCase {
    private func info(count: UInt32 = 400) -> TrickplayInfo {
        TrickplayInfo(sourceId: "film", width: 32, height: 18, columns: 10, rows: 10, count: count, intervalMs: 10_000)
    }

    /// Sheet of 10 × 10 thumbnails, each of one colour: the red level says its column, the green level its row.
    private static func sheet() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for row in 0..<10 {
            for column in 0..<10 {
                context.setFillColor(red: CGFloat(column) / 10, green: CGFloat(row) / 10, blue: 0.5, alpha: 1)
                // Core Graphics counts from the bottom, the sheets from the top.
                context.fill(CGRect(x: column * 32, y: 180 - (row + 1) * 18, width: 32, height: 18))
            }
        }
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func place(of image: CGImage) throws -> (column: Int, row: Int) {
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 16, y: 9))
        return (Int((color.redComponent * 10).rounded()), Int((color.greenComponent * 10).rounded()))
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @MainActor
    func testTheRightThumbnailIsCutOutOfItsSheet() async throws {
        let sheet = try Self.sheet()
        let asked = OSAllocatedUnfairLock(initialState: [UInt32]())
        let preview = TrickplayPreview()
        XCTAssertNil(preview.displaySize, "no picture before the server describes them")
        preview.start(info()) { _, index in
            asked.withLock { $0.append(index) }
            return sheet
        }
        XCTAssertEqual(preview.displaySize, CGSize(width: 240, height: 135))
        XCTAssertNil(preview.thumbnail(at: 0), "nothing downloaded before the mouse is on the bar")

        preview.request(at: 1237) // thumbnail 123: sheet 1, row 2, column 3
        await waitUntil { preview.thumbnail(at: 1237) != nil }
        let image = try XCTUnwrap(preview.thumbnail(at: 1237))
        XCTAssertEqual(image.width, 32)
        XCTAssertEqual(image.height, 18)
        let place = try place(of: image)
        XCTAssertEqual(place.column, 3)
        XCTAssertEqual(place.row, 2)
        preview.request(at: 1500)
        XCTAssertEqual(asked.withLock { $0 }, [1], "one download for the whole sheet")
    }

    @MainActor
    func testOnlyAFewSheetsStayDecodedAndComingBackDownloadsNothing() async throws {
        let sheet = try Self.sheet()
        let asked = OSAllocatedUnfairLock(initialState: [UInt32]())
        let preview = TrickplayPreview()
        preview.start(info(count: 1000)) { _, index in
            asked.withLock { $0.append(index) }
            return sheet
        }
        for index in 0..<5 {
            let seconds = Double(index) * 1000
            preview.request(at: seconds)
            await waitUntil { preview.thumbnail(at: seconds) != nil }
            XCTAssertNotNil(preview.thumbnail(at: seconds))
        }
        XCTAssertNil(preview.thumbnail(at: 0), "the oldest sheet is no longer decoded")
        preview.request(at: 0)
        await waitUntil { preview.thumbnail(at: 0) != nil }
        XCTAssertNotNil(preview.thumbnail(at: 0))
        XCTAssertEqual(asked.withLock { $0 }, [0, 1, 2, 3, 4], "kept as a file: not downloaded twice")
    }

    @MainActor
    func testAMissingSheetIsNotAskedAtEveryMove() async {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let preview = TrickplayPreview()
        preview.start(info()) { _, _ in
            asked.withLock { $0 += 1 }
            return nil
        }
        for second in 0..<20 {
            preview.request(at: Double(second))
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(asked.withLock { $0 }, 1)
        preview.hoverEnded()
        preview.request(at: 5)
        await waitUntil { asked.withLock { $0 } == 2 }
        XCTAssertEqual(asked.withLock { $0 }, 2, "tried again when the mouse comes back")
    }

    /// A sheet of the previous episode that arrives late must not show on the next one.
    @MainActor
    func testALateSheetOfThePreviousVideoIsIgnored() async throws {
        let sheet = try Self.sheet()
        let latch = AsyncLatch()
        let preview = TrickplayPreview()
        preview.start(info()) { _, _ in
            await Task.detached { latch.requestReceived() }.value
            return sheet
        }
        preview.request(at: 0)
        try await latch.waitForRequest()
        preview.start(info()) { _, _ in nil }
        latch.unblock()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(preview.thumbnail(at: 0))
    }

    /// The mouse waits on the bar while the server describes the pictures: they show without having to move it.
    @MainActor
    func testThePictureComesWithTheMouseAlreadyThere() async throws {
        let sheet = try Self.sheet()
        let preview = TrickplayPreview()
        let controller = PlayerController()
        controller.duration = 4000
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlayerScrubber(controller: controller, trickplay: preview, hoverX: 200).frame(width: 400))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(nanoseconds: 100_000_000)
        preview.start(info()) { _, _ in sheet }
        await waitUntil { preview.thumbnail(at: 2000) != nil }
        XCTAssertNotNil(preview.thumbnail(at: 2000))
    }

    @MainActor
    func testThePlayerLoadsThePicturesOfTheVideoAndForgetsThemAtTheEnd() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-trick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("ids=film-1"), line.contains("fields=Trickplay") {
                return (200, #"{"Items":[{"Id":"film-1","Trickplay":{"film-1":{"320":{"Width":320,"Height":134,"TileWidth":10,"TileHeight":10,"ThumbnailCount":700,"Interval":10000}}}}]}"#)
            }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: tempDir)
        model.play(makeItem(id: "film-1", type: "Movie"))
        await waitUntil { model.trickplay.info != nil }
        XCTAssertEqual(model.trickplay.info?.count, 700)
        model.playback = nil
        XCTAssertNil(model.trickplay.info)
    }

    func testThePreviewKeepsTheProportionsOfTheVideo() {
        XCTAssertEqual(TrickplayPreview.displaySize(width: 320, height: 134), CGSize(width: 240, height: 101))
        XCTAssertEqual(TrickplayPreview.displaySize(width: 320, height: 240), CGSize(width: 213, height: 160), "4:3: limited in height")
        XCTAssertEqual(TrickplayPreview.displaySize(width: 0, height: 0), .zero)
    }

    func testTheBubbleFollowsTheMouseWithoutLeavingTheBar() {
        func leading(_ x: CGFloat) -> CGFloat { ScrubberBubbleLayout.leading(x: x, bubbleWidth: 240, barWidth: 700) }
        XCTAssertEqual(leading(350), 230, "centred")
        XCTAssertEqual(leading(5), 0)
        XCTAssertEqual(leading(695), 460)
        XCTAssertEqual(ScrubberBubbleLayout.leading(x: 50, bubbleWidth: 240, barWidth: 100), 0, "bar narrower than the bubble")
    }
}
