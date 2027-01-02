import AppKit
import Foundation
import Network
import Observation
import os

/// Global state of the app. The views read these values and update by themselves.
///
/// This file only holds the state. The behaviour is split by topic:
/// - `AppModel+Session`: launch, sign-in, Quick Connect, sign-out
/// - `AppModel+Connectivity`: network changes, offline mode, reconnection
/// - `AppModel+Library`: libraries, seasons, episodes, refresh
/// - `AppModel+Items`: known items, details, watched state, search, image URLs
/// - `AppModel+Playback`: starting playback, next episode, progress reports
/// - `AppModel+Profiles`: profile switcher and addresses
/// - `AppModel+Featured`: titles of the home banner, picked at random
///
/// Properties written by the extensions cannot be `private` (Swift limits `private` to one file).
@MainActor
@Observable
final class AppModel {
    enum Screen: Equatable { case loading, login, library }

    enum SidebarSection: Hashable {
        case home
        case movies
        case library(String)
        case search
        case favorites
        case downloads
    }

    enum ProbeResult {
        case recovered
        case offline
        case terminal
    }

    var screen: Screen = .loading {
        // A title of a profile that must sign in first is given up: kept, it would leave the one opened next.
        didSet { if screen == .login { pendingSpotlightItem = nil } }
    }
    var selectedSection: SidebarSection = .home
    /// Incremented each time a section is chosen, even the one already shown: the main view then closes
    /// the pages opened in it and shows its first page.
    private(set) var sectionRootRequests = 0
    /// Incremented by the "Back" menu item: the main view closes the current page.
    private(set) var goBackRequests = 0
    /// Page asked by a link (`RouteLink`): the main view opens it in the visible section.
    private(set) var requestedRoute: Route?
    /// The page asked comes from "More like this" (see `LibraryView.open`).
    private(set) var isRequestedFromSuggestion = false
    private(set) var openRequests = 0
    /// Page asked to close by itself (see `closePage`).
    private(set) var routeToClose: Route?
    private(set) var closeRequests = 0
    var selectedGenreFilter: String? = nil
    var client: JellyfinClient?
    var movies: [Movie] = [] { didSet { moviesRevision &+= 1 } }
    /// Counters incremented on every change to the lists: cheap keys to recompute the display.
    private(set) var moviesRevision = 0
    private(set) var libraryRevision = 0
    /// Dynamic libraries discovered on the Jellyfin server.
    var libraries: [UserView] = []
    var selectedLibraryId: String? = nil
    var currentLibrary: UserView? {
        if let selectedLibraryId {
            return libraries.first { $0.id == selectedLibraryId }
        }
        return libraries.first
    }
    /// Items of the library being browsed (paged).
    var libraryItems: [Movie] = [] { didSet { libraryRevision &+= 1 } }
    var libraryLoadGeneration = 0
    /// Library whose items are in `libraryItems` (differs from `selectedLibraryId` as long as nothing is loaded).
    var loadedLibraryId: String?
    /// Sort of the displayed list, so that "Refresh" keeps it.
    var librarySort: (sortBy: String, sortOrder: String) = ("SortName", "Ascending")
    var libraryLoadedAt: Date?
    /// How long an already loaded library is not downloaded again.
    static let libraryFreshness: TimeInterval = 300
    var moviesLoadedAt: Date?
    var libraryTotalCount: UInt32 = 0
    var isLoadingLibrary = false
    /// Message shown when the library cannot be loaded and no saved copy exists.
    var libraryLoadError: String?
    var isLoadingMoreLibraryItems = false

    /// Movies in progress (home).
    var resume: [Movie] = []
    /// Deleted from the server since the profile was opened: the pages already open still hold them in their own lists.
    var deletedIds: Set<String> = []
    /// Next episodes to watch (home).
    var nextUp: [Movie] = []
    /// Recently added movies (home).
    var latest: [Movie] = []
    /// The user's favourites (home row).
    var favorites: [Movie] = []
    /// Titles of the home banner, picked at random in the library (see `AppModel+Featured`).
    var featured: [Movie] = []
    /// True until the first choice of banner titles is made: the banner waits for it rather than showing other
    /// titles that it would replace a moment later.
    var isChoosingFeatured = true
    /// The choice of banner titles in progress: the home and the session can both ask for one at launch.
    @ObservationIgnored var featuredLoad: Task<Void, Never>?
    /// Last grid shown per library ("movies" for the Movies grid). The grids are built again in the background on
    /// each visit: showing this one meanwhile avoids a blank frame (a flicker) before the posters appear.
    @ObservationIgnored var gridCache: [String: CachedGrid] = [:]
    /// Films in HDR, by library (see `MediaFilters`).
    @ObservationIgnored var hdrIdsCache: [String: Set<String>] = [:]
    struct CachedGrid { let query: GridQuery; let content: GridContent }
    /// "Recently added in …": one row per library.
    struct LibraryLatest { let library: UserView; let items: [Movie] }
    var latestByLibrary: [LibraryLatest] = []
    var isLoadingMovies = false
    /// True while we look for what to play in a series or a folder.
    var isResolvingPlayback = false
    /// Incremented by each playback asked for, and by a change of profile: an answer that comes after another request must
    /// not start anything.
    @ObservationIgnored var playRequest = 0
    /// Application settings (see `SettingsModel`).
    let settings = SettingsModel()
    /// Downloads of the open profile (see `DownloadsModel`).
    let downloads = DownloadsModel()
    var playback: Playback? {
        didSet {
            if playback == nil {
                if oldValue != nil { together.playerClosed() }
                trickplay.reset()
                cancelStreamRequest()
                isAskingStillWatching = false
                if musicPlayback == nil { sleepTimer.cancel() }
            }
            if let old = oldValue?.conversion, old.sessionId != playback?.conversion?.sessionId { endConversion(old) }
        }
    }
    /// Window of the library.
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// The address was chosen and the home asked for: requests made before could go to an address of another server.
    var isSessionReady = false
    /// Pauses the playback later (see `SleepTimer`).
    let sleepTimer = SleepTimer()
    /// Controller of the open video player, `musicController` being the one of the music.
    @ObservationIgnored weak var videoController: PlayerController? {
        didSet { together.playerOpened() }
    }
    /// Videos started by themselves since someone last touched the player.
    @ObservationIgnored var startedAlone = 0
    /// "Are you still watching?" is on screen.
    var isAskingStillWatching = false
    /// Quality chosen in the player, for the current video only.
    var streamingQuality: StreamingQuality = .original
    /// True while the server is asked for a converted stream (see `AppModel+Conversion`).
    var isConverting = false
    @ObservationIgnored var conversionTask: Task<Void, Never>?
    /// Quality of the stream being played: the choice goes back to it when another one is refused.
    @ObservationIgnored var playedQuality: StreamingQuality = .original
    /// The player failed to read the current file as it is: never asked for again, whatever the quality.
    @ObservationIgnored var isFileUnreadable = false
    /// Stream that the player gave up: it shows nothing any more, only another stream can bring the picture back.
    @ObservationIgnored var abandonedURL: String?
    var pendingSubtitles: [ExternalSubtitle] = []
    /// Passages spotted by the server (intro, credits) of the current playback.
    var playbackSegments: [MediaSegment] = []
    /// Pictures shown above the seek bar of the current playback.
    let trickplay = TrickplayPreview()
    /// Episode that follows the one playing ("Next episode" card and automatic playback).
    var upNext: Movie?
    /// Episode before the one playing (button and P key of the player).
    var previousEpisode: Movie?
    /// Videos of the list being played, in order (empty: a video played on its own). `upNext` and `previousEpisode` are
    /// then taken from it.
    @ObservationIgnored var videoQueue: [Movie] = []
    /// Item to add to a playlist or a collection: the window to choose it is open.
    var addToListRequest: AddToListRequest?
    /// Incremented after each change of a playlist or a collection: a playlist page reads its content again.
    var listsRevision = 0
    /// What this account may change on the server. Nil until asked (see `loadListRights`).
    var listRights: ListRights?
    /// Covers shown in the picture of each playlist (see `PlaylistPicture`).
    var playlistCovers: [String: [URL]] = [:]
    /// Photos kept on this Mac, already looked for on the disk.
    @ObservationIgnored var playlistPhotos: [String: CachedPhoto] = [:]
    /// Active music track (`Audio`): plays inline with the bottom mini bar without leaving the current page.
    var musicPlayback: Playback?
    /// True when the bottom music mini bar is expanded into the full music player view.
    var isMusicPlayerExpanded = false
    /// Shared controller for the persistent music engine (observed by both mini bar and expanded view).
    let musicController = PlayerController()
    /// Ordered tracks for the active music playback (album, artist discography, or shuffled queue).
    var musicQueue: [Movie] = []
    /// Videos watched at the same time as other people (see `WatchTogether`).
    let together = WatchTogether()
    var showsTogether = false
    /// To ask for what the library does not have (see `RequestsModel`).
    let requests = RequestsModel()
    /// Episode whose next ones were already looked at, and episodes downloaded by themselves (see `AutoDownload`).
    @ObservationIgnored var episodeFollowed: String?
    @ObservationIgnored var watched = AutoDownload.Watched()
    @ObservationIgnored var autoDownloaded: Set<String> = []
    /// Spotlight. Not in the tests, which share it with the app of the user.
    @ObservationIgnored var searchIndex: SearchIndex? = AppPaths.isRunningTests ? nil : SystemSearchIndex()
    /// Title chosen in Spotlight, waiting for its session to open.
    @ObservationIgnored var pendingSpotlightItem: SpotlightItem?
    /// Work on the index: one at a time, in the order asked for.
    @ObservationIgnored var spotlightTask: Task<Void, Never>?
    /// Moments of the audiobooks to come back to (see `BookmarksModel`).
    let bookmarks = BookmarksModel()
    /// Of audiobooks, where the server does not keep them.
    @ObservationIgnored let bookPlaces = BookPlaces()
    /// Lyrics already read.
    @ObservationIgnored var lyricsCache: [String: [LyricLine]] = [:]
    /// The big music player shows the lyrics next to the cover.
    var showsLyrics = false
    /// Track following / preceding the active song in `musicQueue`.
    var nextMusicTrack: Movie?
    var previousMusicTrack: Movie?
    /// Playback reports made so far, and the last one settled (sent or kept) for each item (see `report`).
    @ObservationIgnored var reportCount = 0
    @ObservationIgnored var lastReport: Task<Void, Never>?
    @ObservationIgnored var settledReports: [String: Int] = [:]
    /// Remembers the ordered playable audio siblings loaded for each folder/album item.
    @ObservationIgnored var audioSiblingsByItemId: [String: [Movie]] = [:]
    var loginError: String?
    var promptSecondaryAddress = false
    var showShortcutsHelp = false
    /// Interface appearance (Dark, Light, or System), persisted across launches.
    var appTheme: AppTheme = AppTheme(rawValue: AppModel.userDefaults.string(forKey: AppModel.appThemeKey) ?? "") ?? .dark {
        didSet {
            Self.userDefaults.set(appTheme.rawValue, forKey: Self.appThemeKey)
            applyAppearance()
        }
    }

    /// Applies the chosen theme via AppKit (`NSApp.appearance` + non-player windows) so switching back
    /// to `.system` (`nil`) reliably restores macOS's real system appearance (unlike SwiftUI's
    /// `.preferredColorScheme(nil)`, which keeps the previous override on macOS).
    func applyAppearance() {
        guard let app = NSApp else { return }
        let target = appTheme.nsAppearance
        app.appearance = target
        for window in app.windows where !(window is PlayerWindow) {
            window.appearance = target
        }
    }

    /// Known profiles (one per server and user), their connection state and the requested add page.
    var profiles: [ServerProfile] = []
    var profileStatuses: [String: ProfileStatus] = [:]
    /// When a user is added to an already known server, the sign-in screen starts on this address.
    var loginPrefillServer: String?
    var isAddingProfile = false
    var hasLaunched = false
    var activeAvatarURL: URL?

    /// Offline state and server connectivity.
    var isServerUnreachable = false
    var isRetryingConnection = false
    var offlineAlertMessage: String?
    var corruptProfileStorageError = false
    var lastLoggedInUsername: String = ""
    var proberTask: Task<Void, Never>?
    let proberBackoff = ProberBackoff.newDefault()
    let logger = Logger(subsystem: "com.playfin.app", category: "AppModel")

    #if DEBUG
    var onProbeErrorCaught: ((Error) -> Void)?
    #endif

    init() {
        setupNetworkMonitor()
        together.model = self
        sleepTimer.onEnd = { [weak self] fade in
            // Someone fell asleep: the others go on.
            if self?.playback != nil { self?.together.leave() }
            self?.activeController?.fadeOutAndPause(over: fade)
        }
        sleepTimer.onStart = { [weak self] in self?.activeController?.cancelFade() }
    }

    /// Player of what is being played, video or music.
    var activeController: PlayerController? {
        if playback != nil { return videoController }
        return musicPlayback != nil ? musicController : nil
    }

    // MARK: Internal state used by the extensions

    var networkDebounceTask: Task<Void, Never>?
    var lastNetworkSignature: String?

    /// Items changed since the launch (watched, favourite, played): the cards show them instead of the copy that their
    /// list holds, which can be anywhere (search, a person's page, "Recently added"…).
    var changedItems: [String: Movie] = [:]

    /// Every movie seen in a list, found again by its identifier.
    /// The most recently received from the server replaces the old one: pages therefore always show the up-to-date version.
    var known: [String: Movie] = [:]

    /// Server names obtained at validation, by server identifier (to name the profile created afterwards).
    var validatedServerNames: [String: String] = [:]

    /// Files of the items already read (one request per item and per session, see `VersionChoice`).
    @ObservationIgnored var mediaVersionsCache: [String: [MediaVersion]] = [:]

    /// Trailers, bonuses and similar titles already read (see `RelatedContent`).
    @ObservationIgnored var relatedCache: [String: RelatedContent] = [:]

    /// Fallback album/child artwork for artists or folders that have no primary image of their own.
    struct FallbackArtwork: Equatable {
        let itemId: String
        let tag: String?
        let blurHash: String?
    }
    var fallbackArtwork: [String: FallbackArtwork] = [:]
    @ObservationIgnored var fallbackArtworkRequested: Set<String> = []
    /// Items waiting for a cover, covers found but not shown yet, and searches in progress (see `requestFallbackArtwork`).
    @ObservationIgnored var fallbackArtworkQueue: [Movie] = []
    @ObservationIgnored var fallbackArtworkFound: [String: FallbackArtwork] = [:]
    @ObservationIgnored var fallbackArtworkWorkers = 0

    /// Embedded chapters fetched from Jellyfin or probed via `libmpv` for single-file audiobooks (`.m4b`, `.mp3`, etc.).
    var audiobookChaptersCache: [String: [AudiobookChapter]] = [:]
    @ObservationIgnored var chapterTasks: [String: Task<[AudiobookChapter], Never>] = [:]

    /// Version of the Rust core (UniFFI).
    var rustCoreVersion: String {
        coreVersion()
    }

    /// Host or name of the Jellyfin server for the sidebar.
    var serverHost: String {
        guard let raw = client?.serverUrl(), let url = URL(string: raw) else { return "Jellyfin" }
        return url.host ?? raw
    }

    func movie(id: String) -> Movie? { known[id] }

    func cancelStreamRequest() {
        conversionTask?.cancel()
        conversionTask = nil
        isConverting = false
    }

    /// Shows the first page of a section (sidebar click, menu shortcut), even if it is already selected.
    func showSection(_ section: SidebarSection) {
        selectedSection = section
        sectionRootRequests &+= 1
    }

    func requestGoBack() {
        goBackRequests &+= 1
    }

    /// Closes the page of an item that no longer exists, on top or under others.
    func closePage(_ route: Route) {
        routeToClose = route
        closeRequests &+= 1
    }

    /// `suggestion`: opened from "More like this". Going from one suggestion to the next replaces the page.
    func openPage(_ route: Route, suggestion: Bool = false) {
        requestedRoute = route
        isRequestedFromSuggestion = suggestion
        openRequests &+= 1
    }

    /// The titles of the home banner: picked at random. Without that choice (server unreachable at launch), those
    /// in progress then the new releases.
    var heroMovies: [Movie] {
        if !featured.isEmpty { return featured }
        if isChoosingFeatured && client != nil { return [] }
        var seen = Set<String>()
        let candidates: [Movie] = Array(resume.prefix(3)) + Array(nextUp.prefix(2)) + latest
        return Array(candidates.filter { seen.insert($0.id).inserted }.prefix(5))
    }

    /// Disk cache folder (the system may empty it: this is only a convenience).
    static let cacheDirectory: String = AppPaths.cachesDirectory.path

    private static let lastServerKey = "Playfin_LastServerURL"
    private static let appThemeKey = "Playfin_AppTheme"
    static var userDefaults: UserDefaults = AppPaths.defaults

    static func setUserDefaults(_ defaults: UserDefaults) {
        userDefaults = defaults
    }

    static var defaultServer: String {
        userDefaults.string(forKey: lastServerKey) ?? ""
    }

    static func rememberServer(_ url: String) {
        userDefaults.set(url, forKey: lastServerKey)
    }

    func diagnosticsReport() -> String {
        let profiles = (try? ProfileStore.loadAll()) ?? []
        var seen = Set<String>()
        let servers = profiles.filter { seen.insert($0.serverId).inserted }.map { profile in
            DiagnosticsReport.ServerLine(
                name: profile.serverName,
                addressCount: profile.addresses.count,
                activeAddressLabel: profile.addresses.first { Self.normalizeURL($0.url) == Self.normalizeURL(client?.serverUrl() ?? "") }?.label
            )
        }
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        return DiagnosticsReport.build(
            appVersion: version, coreVersion: rustCoreVersion,
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            servers: servers, settings: settings.values, logs: DiagnosticsReport.recentLogs()
        )
    }

    // MARK: Utilities

    func message(for error: Error) -> String {
        if let jErr = error as? JellyfinError {
            switch jErr {
            case .Network(let msg),
                 .ServerUnreachable(let msg),
                 .NotLoggedIn(let msg),
                 .Unauthorized(let msg),
                 .Forbidden(let msg),
                 .ServerError(let msg),
                 .NotFound(let msg),
                 .UnsupportedServerVersion(let msg),
                 .Decode(let msg),
                 .Cache(let msg),
                 .InvalidInput(let msg),
                 .ServerMismatch(let msg),
                 .Storage(let msg):
                // The core only speaks English.
                return InterfaceLanguage.current == "en" ? msg : translated(jErr)
            }
        }
        return error.localizedDescription
    }

    private func translated(_ error: JellyfinError) -> String {
        switch error {
        case .Network: tr("The network does not answer.")
        case .ServerUnreachable: tr("The server could not be reached.")
        case .NotLoggedIn: tr("You must sign in first.")
        case .Unauthorized: tr("Wrong password, or expired session.")
        case .Forbidden: tr("The server refuses this to your account.")
        case .ServerError: tr("The server has a problem.")
        case .NotFound: tr("The server does not have this item any more.")
        case .UnsupportedServerVersion: tr("This version of the server is too old: 10.9 at least is needed.")
        case .Decode: tr("The answer of the server could not be read.")
        case .Cache, .Storage: tr("The files of the app could not be read or written.")
        case .InvalidInput: tr("This value is not valid.")
        case .ServerMismatch: tr("This address answers with another server.")
        }
    }
}
