import SwiftUI
import AppKit

/// Settings window (⌘,). The core validates and saves the settings; each change applies right away
/// (the player cache and decoding at the next playback).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            ProfilesSettingsTab()
                .tabItem { Label("Profiles", systemImage: "person.2") }
            PlaybackSettingsTab()
                .tabItem { Label("Playback", systemImage: "play.rectangle") }
            PlayerCacheSettingsTab()
                .tabItem { Label("Player cache", systemImage: "memorychip") }
            DownloadsSettingsTab()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            StorageSettingsTab()
                .tabItem { Label("Storage", systemImage: "internaldrive") }
            AdvancedSettingsTab()
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
            AboutSettingsTab()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 720, height: 620)
    }
}

// MARK: - Appearance

struct GeneralSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var language = InterfaceLanguage.chosen()
    private static let languageAtLaunch = InterfaceLanguage.chosen()
    private var openedWith: InterfaceLanguage { Self.languageAtLaunch }

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                HStack(spacing: 16) {
                    ForEach(AppTheme.allCases) { theme in
                        themeCard(theme)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Interface theme")
            } footer: {
                Text("Switches browsing, libraries, details, and settings immediately. The video and audio player stays dark for viewing comfort.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Language", selection: $language) {
                    ForEach(InterfaceLanguage.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: language) { _, value in value.save() }
            } footer: {
                if language != openedWith {
                    Text("Quit Playfin and open it again to change its language.").font(.caption).foregroundStyle(Theme.Colors.warning)
                }
            }
            Section {
                Toggle("Find the titles of the library with Spotlight", isOn: $settings.values.spotlight)
                    .onChange(of: settings.values.spotlight) { _, isOn in model.spotlightChanged(isOn: isOn) }
                Toggle("Small player in the menu bar during music and audiobooks", isOn: $settings.values.menuBarPlayer)
            } header: {
                Text("On this Mac")
            } footer: {
                Text("The titles given to Spotlight stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func themeCard(_ theme: AppTheme) -> some View {
        let isSelected = model.appTheme == theme
        return Button {
            model.appTheme = theme
        } label: {
            VStack(spacing: 10) {
                themePreview(theme)
                    .frame(height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? Theme.Colors.accent : Theme.Colors.hairline,
                                lineWidth: isSelected ? 2 : 1
                            )
                    )
                HStack(spacing: 5) {
                    Image(systemName: theme.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                    Text(theme.label)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                }
                .foregroundStyle(isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func themePreview(_ theme: AppTheme) -> some View {
        switch theme {
        case .dark:
            miniPreviewCanvas(isLight: false)
        case .light:
            miniPreviewCanvas(isLight: true)
        case .system:
            HStack(spacing: 0) {
                miniPreviewCanvas(isLight: true)
                miniPreviewCanvas(isLight: false)
            }
        }
    }

    private func miniPreviewCanvas(isLight: Bool) -> some View {
        ZStack(alignment: .top) {
            (isLight ? Color(red: 0.95, green: 0.95, blue: 0.97) : Color(red: 0.05, green: 0.05, blue: 0.07))
            VStack(spacing: 8) {
                Capsule()
                    .fill(isLight ? Color.black.opacity(0.12) : Color.white.opacity(0.18))
                    .frame(width: 58, height: 10)
                    .padding(.top, 10)
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.14))
                            .frame(height: 36)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
    }
}

/// Languages offered for the sound and the subtitles.
enum LanguageChoices {
    private static let codes = ["fr", "en", "es", "de", "it", "pt", "ja", "ko", "zh", "ar", "ru", "tr"]
    static let all: [(code: String, name: String)] =
        [("", tr("System language"))] + codes.map { ($0, TrackGrouping.name(forLanguage: $0)) }

    /// The languages of this list, after those the user prefers (which may not be in it).
    static func named(including preferred: [String]) -> [(code: String, name: String)] {
        let others = all.filter { !$0.code.isEmpty && !preferred.contains($0.code) }
        return preferred.map { ($0, TrackGrouping.name(forLanguage: $0)) } + others
    }
}

// MARK: - Playback

struct PlaybackSettingsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Preferred languages") {
                Picker("Audio", selection: $settings.values.audioLanguage) {
                    ForEach(LanguageChoices.all, id: \.code) { Text($0.name).tag($0.code) }
                }
                Picker("Subtitles", selection: $settings.values.subtitleLanguage) {
                    ForEach(LanguageChoices.all, id: \.code) { Text($0.name).tag($0.code) }
                }
            }
            Section("Navigation") {
                Picker("Skip back by", selection: $settings.values.skipBackSeconds) {
                    ForEach([5, 10, 15, 30, 60] as [UInt32], id: \.self) { Text("\($0) s").tag($0) }
                }
                Picker("Skip forward by", selection: $settings.values.skipForwardSeconds) {
                    ForEach([5, 10, 15, 30, 60] as [UInt32], id: \.self) { Text("\($0) s").tag($0) }
                }
                Toggle("Automatically play the next episode", isOn: $settings.values.autoPlayNext)
                Picker("Ask if you are still watching", selection: $settings.values.askStillWatchingAfter) {
                    Text("Never").tag(UInt32(0))
                    ForEach([2, 3, 4, 6, 8] as [UInt32], id: \.self) { Text("After \($0) episodes in a row").tag($0) }
                }
                .disabled(!settings.values.autoPlayNext)
            }
            Section("Video") {
                Toggle("Hardware decoding (recommended)", isOn: $settings.values.hardwareDecoding)
                Picker("HDR", selection: $settings.values.hdrMode) {
                    Text("Automatic").tag("auto"); Text("Always convert to SDR").tag("off")
                }
                Text("""
                    Automatic: HDR10 and HLG videos are shown in real HDR on a display that supports it \
                    (MacBook Pro, Pro Display XDR, HDR monitors), and converted to SDR elsewhere.
                    """)
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Smooth motion", isOn: $settings.values.smoothMotion)
                Text("Times the frames on the display: fewer small jerks in 24 fps films on a 60 Hz screen. Uses a little more energy.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Applies at the next playback.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Audio") {
                Picker("Channels", selection: $settings.values.audioChannels) {
                    Text("Automatic (5.1 / 7.1 when available)").tag("auto"); Text("Stereo").tag("stereo")
                }
                Picker("Voices", selection: $settings.values.dialogueBoost) {
                    ForEach(SoundText.boosts, id: \.value) { Text($0.label).tag($0.value) }
                }
                Toggle("Night mode", isOn: $settings.values.nightMode)
                Text("\(SoundText.nightMode) Both can also be changed in the player, in the audio menu.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Send Dolby and DTS to the amplifier (passthrough)", isOn: $settings.values.audioPassthrough)
                Text("""
                    For a receiver connected by HDMI or optical cable: it decodes Dolby Digital, Dolby Digital+ and DTS itself. \
                    Dolby Atmos is played as its 7.1 base: macOS cannot pass TrueHD / Atmos through. Clearer voices and night \
                    mode need the sound to be decoded by the Mac: they replace it. Applies at the next playback.
                    """)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Subtitle style") {
                Picker("Size", selection: $settings.values.subtitleSize) {
                    Text("Extra small").tag("xsmall"); Text("Small").tag("small"); Text("Medium").tag("medium"); Text("Large").tag("large")
                }
                Picker("Colour", selection: $settings.values.subtitleColor) {
                    Text("White").tag("white"); Text("Yellow").tag("yellow"); Text("Green").tag("green")
                }
                Picker("Background", selection: $settings.values.subtitleBackground) {
                    Text("None").tag("none"); Text("Translucent").tag("translucent"); Text("Black").tag("black")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Player cache

struct PlayerCacheSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var customError: String?
    @State private var showsAdvanced = false

    private let presets: [(id: String, name: String)] = [
        ("low", tr("Low")), ("normal", tr("Normal")), ("high", tr("High")), ("custom", tr("Custom"))
    ]

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Picker("Preset", selection: $settings.values.cachePreset) {
                    ForEach(presets, id: \.id) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Maximum memory") {
                    Text("≈ \(settingsCacheMemoryMib(settings: settings.values)) MiB of RAM")
                        .monospacedDigit()
                }
            } header: {
                Text("Playback cache")
            } footer: {
                Text("More cache = fewer interruptions on a slow connection, but more memory used. Applies at the next playback.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if settings.values.cachePreset == "custom" {
                Section("Custom setting") {
                    CacheSlider(
                        title: tr("Memory ahead"), value: $settings.values.customCacheMaxMib,
                        range: 16...4096, step: 16, unit: "MiB"
                    )
                    CacheSlider(
                        title: tr("Memory behind (quick rewind)"), value: $settings.values.customCacheBackMib,
                        range: 8...2048, step: 8, unit: "MiB"
                    )
                    CacheSlider(
                        title: tr("Time kept ahead"), value: $settings.values.customCacheSecs,
                        range: 10...3600, step: 10, unit: "s"
                    )
                    DisclosureGroup("Advanced mpv options", isExpanded: $showsAdvanced) {
                        Text("One option per line (name=value). Only cache, decoding and picture options are accepted.")
                            .font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $settings.values.customMpvOptions)
                            .font(.system(.body, design: .monospaced))
                            .frame(height: 90)
                            .onChange(of: settings.values.customMpvOptions) { _, text in validate(text) }
                            .onAppear { validate(settings.values.customMpvOptions) }
                        if let customError {
                            Text(customError).font(.caption).foregroundStyle(Theme.Colors.error)
                        }
                    }
                }
            }

            Section("Location") {
                Toggle("Keep the cache on disk rather than in memory", isOn: $settings.values.cacheOnDisk)
            }
        }
        .formStyle(.grouped)
    }

    private func validate(_ text: String) {
        do {
            _ = try validateCustomMpvOptions(text: text)
            customError = nil
        } catch {
            customError = model.message(for: error)
        }
    }
}

/// Slider for an integer value (MiB, seconds) with its displayed value.
private struct CacheSlider: View {
    let title: String
    @Binding var value: UInt32
    let range: ClosedRange<Double>
    let step: Double
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(get: { Double(value) }, set: { value = UInt32(($0 / step).rounded() * step) }),
                in: range
            )
        }
    }

    private var formatted: String {
        if unit == "s", value >= 60 {
            let minutes = value / 60, seconds = value % 60
            return seconds == 0 ? "\(minutes) min" : tr("\(minutes) min \(seconds) s")
        }
        if unit == "MiB", value >= 1024 {
            return tr("\(String(format: "%.1f", Double(value) / 1024)) GiB")
        }
        return unit == "MiB" ? tr("\(value) MiB") : "\(value) \(unit)"
    }
}

// MARK: - Downloads

struct DownloadsSettingsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Stepper(value: $settings.values.downloadConnections, in: 1...16) {
                    LabeledContent("Connections per file", value: "\(settings.values.downloadConnections)")
                }
                Stepper(value: $settings.values.downloadConcurrent, in: 1...5) {
                    LabeledContent("Simultaneous downloads", value: "\(settings.values.downloadConcurrent)")
                }
                Stepper(value: $settings.values.downloadRetries, in: 0...20) {
                    LabeledContent("Attempts before failing", value: "\(settings.values.downloadRetries)")
                }
            } header: {
                Text("Speed")
            } footer: {
                Text("On the local network, one connection is often enough. Several connections mainly help remotely.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Speed limit") {
                Toggle("Limit the speed", isOn: Binding(
                    get: { settings.values.downloadBandwidthKbps > 0 },
                    set: { settings.values.downloadBandwidthKbps = $0 ? 5120 : 0 }
                ))
                if settings.values.downloadBandwidthKbps > 0 {
                    let mbps = Double(settings.values.downloadBandwidthKbps) * 8 / 1024
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Maximum speed")
                            Spacer()
                            Text(String(format: "%.0f Mbit/s", mbps)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(settings.values.downloadBandwidthKbps) },
                                set: { settings.values.downloadBandwidthKbps = UInt32(($0 / 128).rounded() * 128) }
                            ),
                            in: 128...51200
                        )
                    }
                }
            }

            Section("Files") {
                LabeledContent("Folder") {
                    HStack {
                        Text(folderPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                        if !settings.values.downloadFolder.isEmpty {
                            Button("Default") { settings.values.downloadFolder = "" }
                        }
                    }
                }
                Picker("Subtitles to download", selection: $settings.values.downloadSubtitles) {
                    Text("Preferred languages").tag("preferred")
                    Text("All").tag("all")
                    Text("None").tag("none")
                }
                Toggle("Delete a download once watched", isOn: $settings.values.deleteAfterWatched)
                Picker("Download the next episodes automatically", selection: $settings.values.downloadNextEpisodes) {
                    Text("Never").tag(UInt32(0))
                    Text("The next one").tag(UInt32(1))
                    ForEach([2, 3, 5, 10] as [UInt32], id: \.self) { Text("The next \($0)").tag($0) }
                }
                .disabled(!model.downloads.canDownload)
                if settings.values.downloadNextEpisodes > 0 {
                    Text("""
                        Starts after two minutes of an episode. Not on a phone's connection sharing, nor with less than 10 GB free \
                        on the disk.
                        """)
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Space used") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(model.downloads.usedBytes), countStyle: .file))
                }
            }

            if !model.downloads.canDownload {
                Section {
                    Label("The server administrator does not allow downloads for this account.",
                          systemImage: "lock.fill")
                        .foregroundStyle(Theme.Colors.warning)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var folderPath: String {
        let values = model.settings.values
        return values.downloadFolder.isEmpty ? DownloadsModel.defaultRoot().path : values.downloadFolder
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = tr("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            model.settings.values.downloadFolder = url.path
        }
    }
}

// MARK: - Storage

struct StorageSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var imageCacheBytes: Int64 = 0
    @State private var confirmation: String?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Images") {
                Picker("Image cache limit", selection: $settings.values.imageCacheLimitMb) {
                    ForEach([500, 1024, 2048, 5120, 10240] as [UInt32], id: \.self) { mb in
                        Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                    }
                }
                LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: imageCacheBytes, countStyle: .file))
                Button("Clear the image cache") {
                    ImageCache.shared.clearDiskCache()
                    refresh()
                    confirmation = tr("Image cache cleared.")
                }
            }
            Section("Downloads") {
                LabeledContent("Space used") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(model.downloads.usedBytes), countStyle: .file))
                }
                Button("Show downloads") {
                    model.selectedSection = .downloads
                    NSApp.keyWindow?.close()
                }
            }
            Section("Metadata") {
                Text("Movie lists, libraries and home kept so they show without waiting for the server. Downloads are never touched.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Clear the metadata cache") {
                    model.clearMetadataCache()
                    confirmation = tr("Metadata cache cleared. It will be rebuilt at the next connection to the server.")
                }
                .disabled(model.client == nil)
            }
            if let confirmation {
                Text(confirmation).font(.caption).foregroundStyle(Theme.Colors.reachable)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onChange(of: settings.values.imageCacheLimitMb) { _, mb in
            ImageCache.shared.applyDiskLimit(megabytes: Int(mb))
        }
    }

    private func refresh() {
        imageCacheBytes = ImageCache.shared.diskCacheSize()
    }
}

// MARK: - Advanced

struct AdvancedSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var exportMessage: String?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Log") {
                Picker("Level of detail", selection: $settings.values.logLevel) {
                    Text("Errors").tag("error"); Text("Warnings").tag("warning")
                    Text("Information").tag("info"); Text("Debug").tag("debug")
                }
                Text("Applies to the player at the next playback. The “Debug” level writes more detail: only enable it for a diagnosis.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Diagnostics") {
                Button("Export the diagnostics…") { export() }
                Text("App, system and server versions, and recent logs. No token or password is included.")
                    .font(.caption).foregroundStyle(.secondary)
                if let exportMessage { Text(exportMessage).font(.caption).foregroundStyle(Theme.Colors.reachable) }
            }
        }
        .formStyle(.grouped)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Playfin-diagnostics.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.diagnosticsReport().write(to: url, atomically: true, encoding: .utf8)
            exportMessage = tr("Diagnostics saved.")
        } catch {
            exportMessage = tr("Could not save: \(error.localizedDescription)")
        }
    }
}
