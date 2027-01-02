import Foundation
import os

/// The network between the app and the server, in the hands of the test: slowed down, cut, plugged in again at the same address.
/// Plain sockets, two threads for each connection.
final class Cable: @unchecked Sendable {
    private struct State {
        var isCut = false
        var isRemoved = false
        /// Bytes per second from the server, all connections together. Nil: as fast as possible.
        var speed: Int?
        /// When the next bytes may leave.
        var next = Date.distantPast
        var received = 0
        var open: Set<Int32> = []
    }

    private let listener: Int32
    private let server: UInt16
    private let state = OSAllocatedUnfairLock(initialState: State())
    let address: String

    init(to address: String) throws {
        guard let port = URL(string: address)?.port else { throw URLError(.badURL) }
        server = UInt16(port)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        var place = Self.place(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isReady = withUnsafeMutablePointer(to: &place) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 64) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard isReady else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        self.address = "http://127.0.0.1:\(UInt16(bigEndian: place.sin_port))"
        Thread.detachNewThread { [weak self] in
            while true {
                let app = accept(listener, nil, nil)
                guard app >= 0, let self else { return }
                plug(app)
            }
        }
    }

    private static func place(port: UInt16) -> sockaddr_in {
        var place = sockaddr_in()
        place.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        place.sin_family = sa_family_t(AF_INET)
        place.sin_port = port.bigEndian
        place.sin_addr.s_addr = inet_addr("127.0.0.1")
        return place
    }

    var speed: Int? {
        get { state.withLock { $0.speed } }
        set { state.withLock { $0.speed = newValue } }
    }

    /// Bytes that came from the server.
    var received: Int { state.withLock { $0.received } }

    /// Every connection is lost at once, and the new ones too.
    func cut() {
        state.withLock { state in
            state.isCut = true
            for socket in state.open { shutdown(socket, SHUT_RDWR) }
        }
    }

    func plugBack() { state.withLock { $0.isCut = false } }

    func remove() {
        cut()
        guard state.withLock({ state in defer { state.isRemoved = true }; return !state.isRemoved }) else { return }
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }

    private func plug(_ app: Int32) {
        let other = socket(AF_INET, SOCK_STREAM, 0)
        var place = Self.place(port: server)
        let isJoined = withUnsafePointer(to: &place) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(other, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        var yes: Int32 = 1
        for end in [app, other] { setsockopt(end, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) }
        let isOpen = state.withLock { state in
            guard isJoined, !state.isCut else { return false }
            state.open.formUnion([app, other])
            return true
        }
        guard isOpen else {
            close(app)
            close(other)
            return
        }
        // Closed once both ways are over.
        let left = OSAllocatedUnfairLock(initialState: 2)
        for (from, to, isAnswer) in [(app, other, false), (other, app, true)] {
            Thread.detachNewThread { [weak self] in
                self?.copy(from: from, to: to, isAnswer: isAnswer)
                shutdown(to, SHUT_WR)
                if isAnswer { shutdown(from, SHUT_RDWR) }
                guard left.withLock({ count in count -= 1; return count == 0 }) else { return }
                self?.state.withLock { $0.open.subtract([app, other]) }
                close(app)
                close(other)
            }
        }
    }

    private func copy(from: Int32, to: Int32, isAnswer: Bool) {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = recv(from, &bytes, bytes.count, 0)
            guard count > 0 else { return }
            if isAnswer { Thread.sleep(forTimeInterval: wait(for: count)) }
            var sent = 0
            while sent < count {
                let done = bytes.withUnsafeBytes { send(to, $0.baseAddress?.advanced(by: sent), count - sent, 0) }
                guard done > 0 else { return }
                sent += done
            }
        }
    }

    private func wait(for count: Int) -> TimeInterval {
        state.withLock { state in
            state.received += count
            guard let speed = state.speed else { return 0 }
            let now = Date()
            state.next = max(state.next, now).addingTimeInterval(Double(count) / Double(speed))
            return state.next.timeIntervalSince(now)
        }
    }
}
