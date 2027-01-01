#if E2E
import AppKit

/// Remote control of "Playfin Test" (`scripts/e2e/ui.py`), for the tests of what is on screen. It only exists in the "E2E"
/// configuration. The app acts on its own windows, from the inside: nothing is asked of macOS (neither Accessibility nor
/// screen recording), and nothing else on the Mac can be seen or touched.
///
/// A request is a file of the app's folder ("12.json"), and so is its answer ("12.answer.json").
@MainActor
final class RemoteControl {
    private static var shared: RemoteControl?
    private let folder = AppPaths.supportDirectory.appendingPathComponent("remote", isDirectory: true)
    private var timer: Timer?
    private var isBusy = false
    /// The last menu that opened, closed at once: it would hold the app until someone chooses.
    private var menu: NSMenu?

    static func start() {
        // Never in an app that keeps the files of a user.
        guard shared == nil, AppPaths.bundleName == "com.playfin.app.e2e" else { return }
        shared = RemoteControl()
    }

    private init() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
            nonisolated(unsafe) let opened = note.object as? NSMenu
            MainActor.assumeIsolated {
                // The menu bar stays as it is: it is read without being opened.
                guard let self, let opened, opened !== NSApp.mainMenu, opened.supermenu == nil else { return }
                self.menu = opened
                opened.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.05, inModes: [.eventTracking, .common])
            }
        }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        guard !isBusy, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              let name = names.filter({ $0.hasSuffix(".json") && !$0.hasSuffix(".answer.json") }).min(),
              let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        isBusy = true
        Task {
            var answer: [String: Any]
            do { answer = try await carryOut(request) } catch { answer = ["error": "\(error)"] }
            answer["windows"] = windows.map {
                ["id": $0.windowNumber, "title": $0.title, "size": [$0.frame.width, $0.frame.height], "key": $0.isKeyWindow,
                 "look": ($0.contentView?.superview ?? $0.contentView)?.effectiveAppearance.name.rawValue ?? "-"]
            }
            let file = folder.appendingPathComponent(name.replacingOccurrences(of: ".json", with: ".answer.json"))
            try? JSONSerialization.data(withJSONObject: answer).write(to: file, options: .atomic)
            isBusy = false
        }
    }

    private struct Problem: Error, CustomStringConvertible {
        let description: String
    }

    /// Front to back.
    private var windows: [NSWindow] { NSApp.orderedWindows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 1 } + popovers }
    private var popovers: [NSWindow] { NSApp.windows.filter { $0.isVisible && !NSApp.orderedWindows.contains($0) && $0.parent != nil } }

    private func window(_ request: [String: Any]) throws -> NSWindow {
        if let id = request["window"] as? Int {
            guard let found = windows.first(where: { $0.windowNumber == id }) else { throw Problem(description: "no window \(id)") }
            return found
        }
        // What is over the others: a popover, then the player, then the library.
        guard let front = popovers.last ?? NSApp.windows.first(where: { $0.isVisible && $0 is PlayerWindow }) ?? windows.first(where: \.canBecomeMain) else {
            throw Problem(description: "no window")
        }
        return front
    }

    /// Points from the top left corner of the content, as in the picture.
    private func point(_ request: [String: Any], in window: NSWindow) throws -> NSPoint {
        guard let view = window.contentView else { throw Problem(description: "empty window") }
        if let label = request["label"] as? String {
            let found = elements(of: window).filter { $0.label == label || $0.value == label }
            let index = request["index"] as? Int ?? 0
            guard found.indices.contains(index) else { throw Problem(description: "no \"\(label)\" (\(found.count) found)") }
            return NSPoint(x: found[index].frame.midX, y: view.bounds.height - found[index].frame.midY)
        }
        guard let x = request["x"] as? Double, let y = request["y"] as? Double else { throw Problem(description: "where?") }
        return NSPoint(x: x, y: view.bounds.height - y)
    }

    private var number = 1
    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ window: NSWindow, clicks: Int = 1) throws -> NSEvent {
        if type == .leftMouseDown || type == .rightMouseDown { number += 1 }
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: number, clickCount: type == .mouseMoved ? 0 : clicks, pressure: type == .leftMouseDown ? 1 : 0
        ) else { throw Problem(description: "no event") }
        return event
    }

    /// As a finger does: both at the same instant are not a click for SwiftUI. A control of AppKit keeps the app in its own loop
    /// until the button goes up: a timer goes on there, a task does not.
    private func press(_ down: NSEvent.EventType, then up: NSEvent.EventType, _ place: NSPoint, _ window: NSWindow, clicks: Int) async throws {
        let (pressed, released) = (try mouse(down, place, window, clicks: clicks), try mouse(up, place, window, clicks: clicks))
        let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.postEvent(released, atStart: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        window.sendEvent(pressed)
        await settle(0.15)
    }

    private func settle(_ seconds: Double = 0.4) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func carryOut(_ request: [String: Any]) async throws -> [String: Any] {
        switch request["do"] as? String {
        case "picture":
            return ["files": [try await picture(of: window(request), to: request["file"] as? String ?? "window")]]
        case "video":
            // The picture of mpv, with its subtitles: the one of the window does not hold it.
            guard let engine = NSApp.windows.lazy.compactMap({ $0.contentView?.firstSubview(MPVNSView.self) }).first,
                  let image = await engine.captureFrame(withSubtitles: true)?.image() else { throw Problem(description: "no video") }
            return ["files": [try write(NSBitmapImageRep(cgImage: image), to: request["file"] as? String ?? "video")]]
        case "tree":
            return ["elements": try elements(of: window(request)).map(\.line)]
        case "click":
            let window = try window(request)
            let place = try point(request, in: window)
            let isRight = request["button"] as? String == "right"
            menu = nil
            window.makeKey()
            for click in 1...(request["count"] as? Int ?? 1) {
                try await press(isRight ? .rightMouseDown : .leftMouseDown, then: isRight ? .rightMouseUp : .leftMouseUp, place, window, clicks: click)
            }
            await settle()
            return menu.map { ["menu": titles(of: $0)] } ?? [:]
        case "choose":
            guard let path = request["path"] as? [String], let root = request["bar"] as? Bool == true ? NSApp.mainMenu : menu else {
                throw Problem(description: "no menu")
            }
            try choose(path, in: root)
            await settle()
            return [:]
        case "menus":
            return ["menu": NSApp.mainMenu.map(titles) ?? []]
        case "drag":
            let window = try window(request)
            guard let toX = request["toX"] as? Double, let toY = request["toY"] as? Double else { throw Problem(description: "to where?") }
            let (from, end) = (try point(request, in: window), try point(["x": toX, "y": toY], in: window))
            window.makeKey()
            NSApp.postEvent(try mouse(.leftMouseDown, from, window), atStart: false)
            for step in 1...10 {
                let part = CGFloat(step) / 10
                let place = NSPoint(x: from.x + (end.x - from.x) * part, y: from.y + (end.y - from.y) * part)
                NSApp.postEvent(try mouse(.leftMouseDragged, place, window), atStart: false)
                await settle(0.02)
            }
            NSApp.postEvent(try mouse(.leftMouseUp, end, window), atStart: false)
            await settle()
            return [:]
        case "hover":
            let window = try window(request)
            try hover(at: point(request, in: window), in: window)
            await settle()
            return [:]
        case "scroll":
            let window = try window(request)
            return try scroll(at: point(request, in: window), in: window, by: request["by"] as? Double ?? 400, sideways: request["sideways"] as? Bool == true)
        case "type":
            let window = try window(request)
            guard let editor = window.firstResponder as? NSTextView else { throw Problem(description: "no text field is active") }
            if request["replace"] as? Bool == true { editor.selectAll(nil) }
            editor.insertText(request["text"] as? String ?? "", replacementRange: editor.selectedRange())
            await settle()
            return [:]
        case "key":
            let window = try window(request)
            try key(request["key"] as? String ?? "", Set(request["with"] as? [String] ?? []), in: window)
            await settle()
            return [:]
        case "state":
            return state
        default:
            throw Problem(description: "unknown request")
        }
    }

    // MARK: Pictures

    /// What the window draws, over what it does not draw itself: the video, or the background of a popover.
    private func picture(of window: NSWindow, to name: String) async throws -> String {
        guard let view = window.contentView else { throw Problem(description: "no picture") }
        func sheet() -> NSBitmapImageRep? {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )
            rep?.size = view.bounds.size
            return rep
        }
        guard let front = sheet() else { throw Problem(description: "no picture") }
        let engine = view.firstSubview(MPVNSView.self)
        let video = await engine?.captureFrame(withSubtitles: true)?.image()
        view.cacheDisplay(in: view.bounds, to: front)
        guard let all = sheet(), let context = NSGraphicsContext(bitmapImageRep: all) else { throw Problem(description: "no picture") }
        let bounds = NSRect(x: 0, y: 0, width: front.pixelsWide, height: front.pixelsHigh)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        // A popover has the background of its frame, outside of what it draws here.
        let isDark = (view.superview ?? view).effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            .map { [.darkAqua, .vibrantDark].contains($0) } ?? true
        (isDark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
        bounds.fill()
        front.draw(in: bounds)
        if let video {
            let scale = min(bounds.width / CGFloat(video.width), bounds.height / CGFloat(video.height))
            let size = NSSize(width: CGFloat(video.width) * scale, height: CGFloat(video.height) * scale)
            // Added to the black, under the light of the controls: they stay readable.
            NSImage(cgImage: video, size: size).draw(
                in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                from: .zero, operation: .plusLighter, fraction: 0.45
            )
        }
        context.flushGraphics()
        return try write(all, to: name)
    }

    private func write(_ rep: NSBitmapImageRep, to name: String) throws -> String {
        let file = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".png")
        guard let data = rep.representation(using: .png, properties: [:]) else { throw Problem(description: "no picture") }
        try data.write(to: file)
        return file.path
    }

    // MARK: Elements

    private struct Element {
        let role: String
        let label: String
        let value: String
        /// From the top left corner of the content.
        let frame: CGRect
        let isEnabled: Bool
        let depth: Int

        var line: String {
            let place = [frame.midX, frame.midY].map { String(Int($0)) }.joined(separator: ",")
            let words = [role, label.isEmpty ? nil : "\"\(label)\"", value.isEmpty ? nil : "= \(value)", "@\(place)", isEnabled ? nil : "(off)"]
            return String(repeating: " ", count: depth) + words.compactMap { $0 }.joined(separator: " ")
        }
    }

    /// What VoiceOver would read. The app only asks about itself: macOS needs no permission for that, and is asked for none.
    private func elements(of window: NSWindow) -> [Element] {
        guard let content = window.contentView, let height = NSScreen.screens.first?.frame.height else { return [] }
        let corner = window.convertToScreen(content.convert(content.bounds, to: nil))
        // These places are counted from the top of the main screen.
        let origin = CGPoint(x: corner.minX, y: height - corner.maxY)
        let (size, frame, pid) = (corner.size, window.frame, getpid())
        let outer = CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        // On the main thread: an app that asks itself is answered where it asks, and SwiftUI must not be read elsewhere.
        return Self.read(pid: pid, window: outer, visible: CGRect(origin: origin, size: size))
    }

    private static func read(pid: pid_t, window: CGRect, visible: CGRect) -> [Element] {
        func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func place(_ element: AXUIElement) -> CGRect {
            var (point, size) = (CGPoint.zero, CGSize.zero)
            if let value = get(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgPoint, &point)
            }
            if let value = get(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgSize, &size)
            }
            return CGRect(origin: point, size: size)
        }
        var found: [Element] = []
        func visit(_ element: AXUIElement, _ depth: Int, _ level: Int) {
            guard level < 80, found.count < 2000 else { return }
            let frame = place(element)
            let role = (get(element, kAXRoleAttribute) as? String ?? "-").replacingOccurrences(of: "AX", with: "")
            let label = [kAXDescriptionAttribute, kAXTitleAttribute].lazy.compactMap { get(element, $0) as? String }.first { !$0.isEmpty } ?? ""
            let value = get(element, kAXValueAttribute).map { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue ?? "" } ?? ""
            var next = depth
            if level > 0, frame.intersects(visible), !label.isEmpty || !value.isEmpty || ["Button", "TextField", "Slider", "PopUpButton"].contains(role) {
                let isEnabled = get(element, kAXEnabledAttribute) as? Bool ?? true
                found.append(Element(
                    role: role, label: label, value: String(value.prefix(160)), frame: frame.offsetBy(dx: -visible.minX, dy: -visible.minY),
                    isEnabled: isEnabled, depth: depth
                ))
                next += 1
            }
            for child in get(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, next, level + 1) }
        }
        let app = AXUIElementCreateApplication(pid)
        let all = get(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        func isClose(_ one: CGRect) -> Bool { abs(one.minX - window.minX) < 3 && abs(one.minY - window.minY) < 3 && abs(one.width - window.width) < 3 }
        // A popover is inside the window that opened it.
        func search(_ element: AXUIElement, _ level: Int) -> AXUIElement? {
            if level > 0, get(element, kAXRoleAttribute) as? String == kAXPopoverRole { return element }
            guard level < 12 else { return nil }
            for child in get(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = search(child, level + 1) { return found }
            }
            return nil
        }
        // The one in front first: the player is exactly over the library.
        if let root = all.first(where: { isClose(place($0)) }) ?? all.lazy.compactMap({ search($0, 0) }).first { visit(root, 0, 0) }
        return found
    }

    // MARK: Menus

    private func titles(of menu: NSMenu) -> [String] {
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.flatMap { item -> [String] in
            guard !item.isSeparatorItem, !item.isHidden else { return [] }
            let line = item.title + (item.state == .on ? " ✓" : "") + (item.isEnabled ? "" : " (off)")
            return [line] + (item.submenu.map { titles(of: $0).map { "\(item.title) ▸ \($0)" } } ?? [])
        }
    }

    private func choose(_ path: [String], in root: NSMenu) throws {
        var menu = root
        for (depth, title) in path.enumerated() {
            menu.delegate?.menuNeedsUpdate?(menu)
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                throw Problem(description: "no \"\(title)\" in \(menu.items.map(\.title))")
            }
            if depth == path.count - 1 {
                guard menu.items[index].isEnabled else { throw Problem(description: "\"\(title)\" is off") }
                menu.performActionForItem(at: index)
            } else if let submenu = menu.items[index].submenu {
                menu = submenu
            }
        }
    }

    // MARK: Mouse and keys

    /// The tracking areas are told by macOS, which only follows the real mouse: told here.
    private func hover(at point: NSPoint, in window: NSWindow) throws {
        let moved = try mouse(.mouseMoved, point, window)
        PretendedMouse.place = (window, point)
        func visit(_ view: NSView) {
            for area in view.trackingAreas {
                guard let owner = area.owner as? NSResponder else { continue }
                let rect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                let isInside = rect.contains(view.convert(point, from: nil))
                if let event = NSEvent.enterExitEvent(
                    with: isInside ? .mouseEntered : .mouseExited, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil
                ) {
                    if isInside { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
                }
                if isInside, area.options.contains(.mouseMoved) { owner.mouseMoved(with: moved) }
            }
            view.subviews.forEach(visit)
        }
        if let content = window.contentView { visit(content) }
        NSApp.postEvent(moved, atStart: false)
    }

    private func scroll(at point: NSPoint, in window: NSWindow, by distance: Double, sideways: Bool) throws -> [String: Any] {
        var found: NSScrollView?
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView, !scroll.isHiddenOrHasHiddenAncestor,
               scroll.bounds.contains(scroll.convert(point, from: nil)),
               sideways ? document.frame.width > scroll.contentSize.width + 1 : document.frame.height > scroll.contentSize.height + 1 { found = scroll }
            view.subviews.forEach(visit)
        }
        if let content = window.contentView { visit(content) }
        guard let found, let document = found.documentView else { throw Problem(description: "nothing scrolls there") }
        let clip = found.contentView
        var origin = clip.bounds.origin
        if sideways { origin.x += distance } else { origin.y += document.isFlipped ? distance : -distance }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        found.reflectScrolledClipView(clip)
        return ["at": [clip.bounds.minX, clip.bounds.minY], "of": [document.frame.width, document.frame.height]]
    }

    private static let keys: [String: (UInt16, String)] = [
        "return": (36, "\r"), "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7F}"), "escape": (53, "\u{1B}"), "left": (123, "\u{F702}"),
        "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"), "a": (0, "a"), "c": (8, "c"), "f": (3, "f"), "m": (46, "m"),
        "n": (45, "n"), "p": (35, "p"), "s": (1, "s"), "w": (13, "w"), "[": (33, "["), "]": (30, "]")
    ]

    private func key(_ name: String, _ modifiers: Set<String>, in window: NSWindow) throws {
        guard let (code, text) = Self.keys[name] else { throw Problem(description: "unknown key \(name)") }
        let all: [String: NSEvent.ModifierFlags] = ["cmd": .command, "shift": .shift, "option": .option, "control": .control]
        let flags = modifiers.reduce(into: NSEvent.ModifierFlags()) { flags, name in flags.formUnion(all[name] ?? []) }
        window.makeKey()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code
            ) else { throw Problem(description: "no event") }
            NSApp.postEvent(event, atStart: false)
        }
    }

    // MARK: State

    /// What the picture cannot tell for sure.
    private var state: [String: Any] {
        let players = NSApp.windows.lazy.compactMap { $0.contentView?.firstSubview(MPVNSView.self) }
        guard let view = players.first(where: { $0.currentURL != nil }) else { return ["playing": false] }
        let names = [
            "time-pos", "duration", "pause", "speed", "volume", "sid", "secondary-sid", "sub-delay", "secondary-sub-delay", "aid", "width", "height",
            "eof-reached"
        ]
        return ["playing": true, "mpv": Dictionary(uniqueKeysWithValues: names.map { ($0, view.mpvProperty($0)) })]
    }
}

/// SwiftUI looks where the mouse is before it believes a hover. In this app, it is where the remote control says; the real one
/// does not move.
@MainActor
private enum PretendedMouse {
    /// On the screen. Read by any thread, written by the remote control only.
    nonisolated(unsafe) static var onScreen: NSPoint?
    static var place: (window: NSWindow, point: NSPoint)? {
        didSet {
            onScreen = place.map { $0.window.convertPoint(toScreen: $0.point) }
            _ = isInstalled
        }
    }

    private static let isInstalled: Bool = {
        exchange(NSWindow.self, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream), #selector(getter: NSWindow.pretendedMouseLocation))
        if let meta: AnyClass = object_getClass(NSEvent.self) {
            exchange(meta, #selector(getter: NSEvent.mouseLocation), #selector(getter: NSEvent.pretendedMouseLocation))
        }
        return true
    }()

    private static func exchange(_ type: AnyClass, _ one: Selector, _ other: Selector) {
        guard let first = class_getInstanceMethod(type, one), let second = class_getInstanceMethod(type, other) else { return }
        method_exchangeImplementations(first, second)
    }
}

private extension NSWindow {
    @objc var pretendedMouseLocation: NSPoint {
        guard let place = PretendedMouse.place else { return self.pretendedMouseLocation }
        return place.window === self ? place.point : convertPoint(fromScreen: place.window.convertPoint(toScreen: place.point))
    }
}

private extension NSEvent {
    @objc class var pretendedMouseLocation: NSPoint {
        PretendedMouse.onScreen ?? self.pretendedMouseLocation
    }
}

private extension NSView {
    func firstSubview<T: NSView>(_ type: T.Type) -> T? {
        for view in subviews {
            if let found = view as? T ?? view.firstSubview(type) { return found }
        }
        return nil
    }
}
#endif
