import CoreSpotlight
import SwiftUI

@main
struct PlayfinApp: App {
    @State private var model = AppModel()

    init() {
        // One window: a second one would play everything twice.
        NSWindow.allowsAutomaticWindowTabbing = false
        #if E2E
        RemoteControl.start()
        #endif
    }

    var body: some Scene {
        WindowGroup("Playfin") {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                EmptyView()
            } else {
                ContentView()
                    .environment(model)
                    .frame(minWidth: 980, minHeight: 660)
                    .tint(Theme.Colors.accent)
                    .onAppear { model.applyAppearance() }
                    .onContinueUserActivity(CSSearchableItemActionType) { activity in
                        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                        model.openFromSpotlight(id)
                    }
                    .onOpenURL { model.open($0) }
                    // In the window already open, not in a new one.
                    .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add a server address…") {
                    model.showAddAddress()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.screen != .library)
            }
            CommandGroup(after: .newItem) {
                Button("Watch together…") { model.showsTogether = true }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.screen != .library || model.playback != nil || (model.isServerUnreachable && model.together.group == nil))
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard shortcuts") { model.showShortcutsHelp = true }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
            }
            CommandMenu("Profiles") {
                ForEach(Array(model.profiles.prefix(9).enumerated()), id: \.element.id) { index, profile in
                    Button("\(profile.userName) — \(profile.serverName)") { model.switchProfile(profile) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.control, .command])
                }
                Divider()
                Button("Add a server…") { model.beginAddServer() }
            }
            CommandMenu("Playback") {
                Group {
                    Button("Play / pause") { model.command(goesOn: true) { $0.togglePlayPause() } }
                    Button("Next episode") { model.command(goesOn: true) { $0.playNextEpisode?() } }
                        .disabled(model.upNext == nil)
                    Button("Previous episode") { model.command(goesOn: false) { $0.playPreviousEpisode?() } }
                        .disabled(model.previousEpisode == nil)
                    Divider()
                    // Keys of the player window: given to the menu, they would also work while typing in the main one.
                    Button("Take a picture of the video (⇧S)") { model.takePicture(withSubtitles: true) }
                    Button("Take a picture without the subtitles (⌥⇧S)") { model.takePicture(withSubtitles: false) }
                }
                .disabled(model.playback == nil)
            }
            CommandGroup(after: .sidebar) {
                Button("Back") {
                    model.requestGoBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.playback != nil)

                Divider()

                Button("Home") {
                    model.showSection(.home)
                }
                .keyboardShortcut("1", modifiers: .command)
                // The player has its own window: the page behind must not change during playback.
                .disabled(model.playback != nil)

                Button("Library") {
                    let library = model.libraries.first { $0.collectionType == "movies" } ?? model.libraries.first
                    model.showSection(library.map { .library($0.id) } ?? .movies)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model.playback != nil)

                Button("Search") {
                    model.showSection(.search)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.playback != nil)

                Button("Quick Search") {
                    model.showSection(.search)
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model.playback != nil)

                Button("Downloads") {
                    model.showSection(.downloads)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model.playback != nil)

                Button("Favourites") {
                    model.showSection(.favorites)
                }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(model.playback != nil)
            }
        }

        MenuBarExtra("Playfin", systemImage: "music.note", isInserted: Binding(
            get: { model.showsMenuBarPlayer }, set: { model.showsMenuBarPlayer = $0 }
        )) {
            MenuBarPlayer()
                .environment(model)
                .tint(Theme.Colors.accent)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .tint(Theme.Colors.accent)
                .onAppear { model.applyAppearance() }
        }
    }
}

/// Chooses the screen to show depending on the app state.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var playerWindow = PlayerWindowController()

    var body: some View {
        Group {
            switch model.screen {
            case .loading:
                ZStack {
                    Theme.Colors.background.ignoresSafeArea()
                    ProgressView().controlSize(.large)
                }
                .task { await model.start() }
            case .login:
                LoginView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Colors.background.ignoresSafeArea())
            case .library:
                LibraryView()
            }
        }
        .transition(.opacity)
        .animation(Theme.Motion.standard, value: model.screen)
        // Persistent invisible music audio engine (zero gap between mini bar and expanded view).
        .background(MusicEngineHost())
        // Full music player overlay expanded from the bottom mini bar.
        .overlay {
            if model.isMusicPlayerExpanded, let music = model.musicPlayback {
                ExpandedMusicPlayerView(playback: music)
                    .transition(.opacity)
            }
        }
        .animation(Theme.Motion.page, value: model.isMusicPlayerExpanded)
        // The player has its own window (see `PlayerWindowController`): nothing here changes during playback.
        .background(HostWindowReader {
            playerWindow.hostWindow = $0
            model.mainWindow = $0
        })
        // Each new item (next episode, another video started meanwhile) goes through `show`: the window title follows.
        .onChange(of: model.playback?.movie.id) { _, id in
            if id != nil { playerWindow.show(model: model) } else { playerWindow.close() }
        }
        .sheet(isPresented: Binding(
            get: { model.showShortcutsHelp },
            set: { model.showShortcutsHelp = $0 }
        )) {
            ShortcutsHelpView()
        }
        .sheet(isPresented: Binding(get: { model.showsTogether }, set: { model.showsTogether = $0 })) { TogetherSheet() }
        .sheet(isPresented: Binding(
            get: { model.promptSecondaryAddress },
            set: { model.promptSecondaryAddress = $0 }
        )) {
            SecondaryAddressSheet()
        }
        .sheet(item: Binding(
            get: { model.addToListRequest },
            set: { model.addToListRequest = $0 }
        )) { AddToListSheet(item: $0.item) }
        .alert("Profile storage corrupted", isPresented: Binding(
            get: { model.corruptProfileStorageError },
            set: { model.corruptProfileStorageError = $0 }
        )) {
            Button("Reset and repair", role: .destructive) {
                do {
                    try model.repairCorruptProfileStorage()
                } catch {
                    model.offlineAlertMessage = tr("Repair failed: \(error.localizedDescription)")
                }
            }
            Button("Cancel", role: .cancel) {
                model.corruptProfileStorageError = false
            }
        } message: {
            Text("The local profile storage is corrupted. Do you want to reset it? A backup will be kept.")
        }
    }
}
