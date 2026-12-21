import AppKit
import SwiftUI

/// Chromeless Cinema Pure floating navigation bar: centered Liquid Glass pill for top-level
/// sections (`Home · Movies · Shows · Search`) and discreet glass controls on the right.
struct FloatingNavBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isWindowFullScreen) private var isFullScreen
    @Environment(\.openSettings) private var openSettings

    let activeSection: AppModel.SidebarSection

    @Namespace private var pillNamespace
    @State private var showProfilePopover = false
    @State private var isRefreshing = false
    @State private var confirmSignOut = false

    /// Primary video libraries shown directly in the floating pill (Movies & TV Shows).
    private var primaryLibraries: [UserView] {
        model.libraries.filter { lib in
            let type = lib.collectionType?.lowercased()
            return type == "movies" || type == "tvshows"
        }
    }

    /// Any remaining libraries (Audiobooks, Music, etc.) grouped under the `Others` menu.
    private var otherLibraries: [UserView] {
        let primaryIds = Set(primaryLibraries.map(\.id))
        return model.libraries.filter { !primaryIds.contains($0.id) }
    }

    private var isOtherLibrarySelected: Bool {
        guard case .library(let id) = activeSection else { return false }
        return otherLibraries.contains { $0.id == id }
    }

    private var activeOtherName: String {
        guard case .library(let id) = activeSection,
              let lib = otherLibraries.first(where: { $0.id == id }) else {
            return "Others"
        }
        return lib.name
    }

    var body: some View {
        ZStack {
            // Left: native window buttons only when in full screen (macOS hides the title bar then).
            HStack {
                if isFullScreen {
                    StandardWindowButtons().fixedSize()
                }
                Spacer()
                rightControls
            }

            // Center: floating Liquid Glass navigation pill.
            navigationPill
        }
        .padding(.horizontal, 22)
        .padding(.top, isFullScreen ? 14 : 12)
        .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                if let profile = model.activeProfile { model.signOut(profile) } else { model.logout() }
            }
        } message: {
            Text("This profile's token is deleted and its cache cleared. Downloads stay on disk.")
        }
    }

    private var navigationPill: some View {
        HStack(spacing: 2) {
            navTab("Home", section: .home)

            if model.libraries.isEmpty {
                navTab("Movies", section: .movies)
            } else {
                ForEach(primaryLibraries, id: \.id) { lib in
                    navTab(lib.name, section: .library(lib.id))
                }
                if !otherLibraries.isEmpty {
                    otherLibrariesMenu
                }
            }

            navTab("Search", section: .search)
        }
        .padding(4)
        .background(CinemaGlassCapsule(borderOpacity: 0.28, shadowRadius: 20))
    }

    private func navTab(_ title: String, section: AppModel.SidebarSection) -> some View {
        let isSelected = activeSection == section
        return Button {
            model.showSection(section)
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 6.5)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Theme.Colors.surfaceSelected)
                            .overlay(Capsule().strokeBorder(Theme.Colors.glassBorder, lineWidth: 0.7))
                            .matchedGeometryEffect(id: "activeNavPill", in: pillNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(Theme.Motion.standard, value: activeSection)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var otherLibrariesMenu: some View {
        Menu {
            ForEach(otherLibraries, id: \.id) { lib in
                Button {
                    model.showSection(.library(lib.id))
                } label: {
                    HStack {
                        Text(lib.name)
                        if activeSection == .library(lib.id) {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(activeOtherName)
                    .font(.system(size: 13.5, weight: isOtherLibrarySelected ? .semibold : .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(isOtherLibrarySelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background {
                if isOtherLibrarySelected {
                    Capsule()
                        .fill(Theme.Colors.surfaceSelected)
                        .overlay(Capsule().strokeBorder(Theme.Colors.glassBorder, lineWidth: 0.7))
                }
            }
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var rightControls: some View {
        HStack(spacing: 10) {
            // Discreet Downloads circle appears only when downloads are active, offline, or on Downloads.
            if model.downloads.activeCount > 0 || model.isServerUnreachable || activeSection == .downloads {
                Button {
                    model.showSection(.downloads)
                } label: {
                    let isSelected = activeSection == .downloads
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? Theme.Colors.accentForeground : Theme.Colors.textPrimary)
                            .frame(width: 34, height: 34)
                            .background {
                                if isSelected {
                                    Circle().fill(Theme.Colors.accent)
                                } else {
                                    CinemaGlassCircle(borderOpacity: 0.28)
                                }
                            }

                        if model.downloads.activeCount > 0 {
                            Circle()
                                .fill(Theme.Colors.accent)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.Colors.background, lineWidth: 1.5))
                                .offset(x: 1, y: -1)
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .help(model.downloads.activeCount > 0
                      ? "Downloads (\(model.downloads.activeCount) in progress)"
                      : "Downloads (⌘3)")
                .accessibilityLabel("Downloads")
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            // Single clean frosted profile circle top-right (Favourites, Downloads, Profiles, Refresh, Settings).
            Button {
                showProfilePopover.toggle()
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    if let profile = model.activeProfile, model.activeAvatarURL != nil {
                        ProfileAvatar(
                            profile: profile,
                            imageURL: model.activeAvatarURL,
                            size: 34
                        )
                        .overlay(Circle().strokeBorder(Theme.Colors.glassBorder, lineWidth: 0.9))
                        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .frame(width: 34, height: 34)
                            .background(CinemaGlassCircle(borderOpacity: 0.28))
                    }

                    if model.isServerUnreachable {
                        Circle()
                            .fill(Theme.Colors.unreachable)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Theme.Colors.background, lineWidth: 1.5))
                            .offset(x: 1, y: 1)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .help("Profile & server")
            .accessibilityLabel("Profile and server menu")
            .popover(isPresented: $showProfilePopover, arrowEdge: .bottom) {
                profileMenuPopover
            }
        }
    }

    private var profileMenuPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Active profile & connection status header
            HStack(spacing: 10) {
                ProfileAvatar(
                    profile: model.activeProfile,
                    imageURL: model.activeAvatarURL,
                    size: 34
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.activeProfile?.userName ?? "Playfin")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.isServerUnreachable ? Theme.Colors.unreachable : Theme.Colors.reachable)
                            .frame(width: 6, height: 6)
                        Text(model.serverHost.isEmpty
                             ? (model.isServerUnreachable ? "Offline" : "Connected")
                             : model.serverHost)
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    Task {
                        isRefreshing = true
                        await model.refresh()
                        isRefreshing = false
                    }
                } label: {
                    Group {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .medium))
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.Colors.surface))
                }
                .buttonStyle(.plain)
                .disabled(isRefreshing)
                .help("Refresh the library")
                .accessibilityLabel("Refresh the library")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider().overlay(Theme.Colors.hairline)

            popoverRow(title: "Favourites", systemImage: "heart", isSelected: activeSection == .favorites, shortcut: "⌘4") {
                showProfilePopover = false
                model.showSection(.favorites)
            }

            popoverRow(
                title: model.downloads.activeCount > 0 ? "Downloads (\(model.downloads.activeCount))" : "Downloads",
                systemImage: "arrow.down.circle",
                isSelected: activeSection == .downloads,
                shortcut: "⌘3"
            ) {
                showProfilePopover = false
                model.showSection(.downloads)
            }

            if model.profiles.count > 1 {
                Divider().overlay(Theme.Colors.hairline)
                Text("PROFILES")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                ForEach(model.profiles, id: \.id) { profile in
                    let isCurrent = profile.id == model.activeProfileKey
                    popoverRow(
                        title: "\(profile.userName) · \(profile.serverName)",
                        systemImage: isCurrent ? "checkmark" : "person.crop.circle",
                        isSelected: isCurrent
                    ) {
                        showProfilePopover = false
                        if !isCurrent { model.switchProfile(profile) }
                    }
                }
            }

            Divider().overlay(Theme.Colors.hairline)

            popoverRow(title: "Add a server…", systemImage: "plus") {
                showProfilePopover = false
                model.beginAddServer()
            }

            popoverRow(title: "Settings…", systemImage: "gearshape", shortcut: "⌘,") {
                showProfilePopover = false
                openSettings()
            }

            popoverRow(title: "Keyboard shortcuts", systemImage: "keyboard", shortcut: "⇧⌘/") {
                showProfilePopover = false
                model.showShortcutsHelp = true
            }

            Divider().overlay(Theme.Colors.hairline)

            popoverRow(title: "Sign out", systemImage: "rectangle.portrait.and.arrow.right", isDestructive: true) {
                showProfilePopover = false
                confirmSignOut = true
            }
        }
        .padding(10)
        .frame(width: 268)
    }

    private func popoverRow(
        title: String,
        systemImage: String,
        isSelected: Bool = false,
        shortcut: String? = nil,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(isDestructive ? Theme.Colors.error : Theme.Colors.textSecondary)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isDestructive ? Theme.Colors.error : Theme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Theme.Colors.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The red and green window buttons made by AppKit itself (`standardWindowButton`), shown only in full screen
/// where macOS hides the title bar.
struct StandardWindowButtons: NSViewRepresentable {
    private static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    func makeNSView(context: Context) -> NSStackView {
        let coordinator = context.coordinator
        var buttons: [NSView] = []
        if let close = NSWindow.standardWindowButton(.closeButton, for: Self.style) {
            close.target = coordinator
            close.action = #selector(Coordinator.close(_:))
            close.toolTip = "Close the window"
            buttons.append(close)
        }
        if let zoom = NSWindow.standardWindowButton(.zoomButton, for: Self.style) {
            zoom.target = coordinator
            zoom.action = #selector(Coordinator.leaveFullScreen(_:))
            zoom.toolTip = "Leave full screen"
            buttons.append(zoom)
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.spacing = 6
        coordinator.stack = stack
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        if let window = stack.window,
           let close = window.standardWindowButton(.closeButton),
           let minimize = window.standardWindowButton(.miniaturizeButton) {
            let gap = minimize.frame.minX - close.frame.maxX
            if gap > 0 { stack.spacing = gap }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        weak var stack: NSStackView?

        @objc func close(_ sender: Any?) { stack?.window?.performClose(nil) }
        @objc func leaveFullScreen(_ sender: Any?) { stack?.window?.toggleFullScreen(nil) }
    }
}
