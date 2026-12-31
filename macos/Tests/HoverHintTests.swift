import AppKit
import SwiftUI
import XCTest
@testable import Playfin

/// The explanations of the buttons of a library.
@MainActor
final class HoverHintTests: AppTestCase {
    /// The explanation goes over the page that is below the button, not behind it.
    func testTheExplanationShowsOverThePage() throws {
        XCTAssertFalse(try hasText(isShown: false))
        XCTAssertTrue(try hasText(isShown: true))
    }

    /// Light pixels (the text) in a black page, under the button.
    private func hasText(isShown: Bool) throws -> Bool {
        let page = VStack(spacing: 0) {
            HStack {
                Spacer()
                Color.gray.frame(width: 30, height: 30).modifier(HoverHint(text: "A title at random among these", isShown: isShown))
            }
            .padding(10)
            .zIndex(1)
            ScrollView { Color.black.frame(height: 400) }
        }
        .frame(width: 400, height: 200)
        let view = NSHostingView(rootView: page)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = image.pixelsWide / 400
        for y in 52..<75 {
            for x in 200..<395 where (image.colorAt(x: x * scale, y: y * scale)?.brightnessComponent ?? 0) > 0.7 { return true }
        }
        return false
    }
}
