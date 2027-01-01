import Foundation

/// Every location used by the app, in one place.
///
/// During unit tests (the app hosts the tests), **nothing** may touch the real user data: profiles, settings,
/// caches, sessions and preferences are redirected to a temporary folder specific to the test process.
/// Without this, a test that cleared the profiles used to erase the user's real ones.
enum AppPaths {
    /// "com.playfin.app". The test copy of the app ("E2E" configuration) has another one, and so its own files.
    static let bundleName = Bundle.main.bundleIdentifier ?? "com.playfin.app"
    /// "Playfin": name of the folders in Movies and Pictures.
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Playfin"

    /// Where an app keeps its things, from what makes it different from another one.
    struct Places {
        let identifier: String
        let name: String

        private func folder(_ directory: FileManager.SearchPathDirectory, _ last: String) -> URL {
            FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(last, isDirectory: true)
        }

        var support: URL { folder(.applicationSupportDirectory, identifier) }
        var caches: URL { folder(.cachesDirectory, identifier) }
        /// Downloads, unless another folder is chosen.
        var movies: URL { folder(.moviesDirectory, name) }
        /// Pictures taken in the player.
        var pictures: URL { folder(.picturesDirectory, name) }
    }

    static let places = Places(identifier: bundleName, name: appName)

    /// True when the code runs inside an XCTest process.
    static let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()

    /// Temporary root used by the tests (one per process).
    static let testRoot: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlayfinTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    nonisolated(unsafe) static var supportDirectoryOverride: URL?

    /// Durable data: profiles, settings, installation identifier, downloads database.
    static var supportDirectory: URL {
        if let override = supportDirectoryOverride { return override }
        let dir = isRunningTests
            ? testRoot.appendingPathComponent("support", isDirectory: true)
            : places.support
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Caches (the system may empty them: this is only a convenience).
    static var cachesDirectory: URL {
        let dir = isRunningTests
            ? testRoot.appendingPathComponent("caches", isDirectory: true)
            : places.caches
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Name of the sessions file and of its preferences (also the Keychain service of the older versions):
    /// separate during tests.
    static var sessionService: String {
        isRunningTests ? "\(bundleName).tests" : bundleName
    }

    /// Preferences: a separate domain during tests.
    static var defaultsDomain: String { isRunningTests ? "\(bundleName).tests" : bundleName }
    static var defaults: UserDefaults {
        isRunningTests ? (UserDefaults(suiteName: "\(bundleName).tests") ?? .standard) : .standard
    }
}
