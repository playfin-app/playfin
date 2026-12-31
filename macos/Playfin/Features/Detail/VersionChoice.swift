import SwiftUI

/// Texts describing one of the files of an item (pure functions, tested).
enum VersionText {
    /// "2160p", "Extended": the server's name, otherwise the resolution, otherwise a number.
    static func title(_ version: MediaVersion, position: Int) -> String {
        version.name ?? resolution(version) ?? tr("Version \(position + 1)")
    }

    /// "4K UHD · HDR10 · HEVC · 48 GB": what helps to choose.
    static func details(_ version: MediaVersion) -> String {
        let size = version.sizeBytes.map { bytes in
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return [resolution(version), MediaInfoText.quality(version.info), version.info.videoCodec?.uppercased(), size]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func resolution(_ version: MediaVersion) -> String? {
        formatResolutionTier(width: version.info.width.map { Int($0) }, height: version.info.height.map { Int($0) })
    }
}

/// File chosen for an item that has several, remembered on this Mac: "Continue watching" then resumes the same one.
/// `account`: each profile has its own choices (see `SessionStore.accountKey`).
enum VersionMemory {
    private static func key(_ itemId: String, _ account: String) -> String { "Playfin_Version_\(account)_\(itemId)" }

    @MainActor static func load(itemId: String, account: String?) -> String? {
        account.flatMap { AppModel.userDefaults.string(forKey: key(itemId, $0)) }
    }

    /// `versionId` nil: back to the default file.
    @MainActor static func save(_ versionId: String?, itemId: String, account: String?) {
        guard let account else { return }
        if let versionId {
            AppModel.userDefaults.set(versionId, forKey: key(itemId, account))
        } else {
            AppModel.userDefaults.removeObject(forKey: key(itemId, account))
        }
    }
}

extension AppModel {
    /// The open profile, for what this Mac remembers about it.
    var account: String? { client?.sessionInfo().map { SessionStore.accountKey(serverId: $0.serverId, userId: $0.userId) } }

    /// Files of an item, the default one first (one request per item and per session).
    func mediaVersions(for itemId: String) async -> [MediaVersion] {
        if let cached = mediaVersionsCache[itemId] { return cached }
        guard let client, let versions = try? await client.mediaVersions(itemId: itemId), self.client === client else { return [] }
        mediaVersionsCache[itemId] = versions
        // The remembered file was deleted from the server: back to the default one.
        if let remembered = VersionMemory.load(itemId: itemId, account: account), !versions.isEmpty, !versions.contains(where: { $0.id == remembered }) {
            VersionMemory.save(nil, itemId: itemId, account: account)
        }
        return versions
    }

    /// Description of a file of an item: the chosen one, otherwise the one that would be played.
    func mediaInfo(for itemId: String, versionId: String? = nil) async -> MediaInfo? {
        let versions = await mediaVersions(for: itemId)
        let wanted = playedVersion(of: itemId, chosen: versionId)
        return (versions.first { $0.id == wanted } ?? versions.first)?.info
    }

    /// File to play for an item, nil for the default one: the one chosen on its page, otherwise the downloaded one,
    /// otherwise the last one chosen.
    func playedVersion(of itemId: String, chosen: String?) -> String? {
        if let chosen { return chosen }
        if downloads.localFile(for: itemId) != nil { return downloads.chosenVersion(of: itemId) }
        return VersionMemory.load(itemId: itemId, account: account)
    }
}

/// "Version" button of the detail pages, only for an item with several files (4K and 1080p, extended cut…).
struct DetailVersionButton: View {
    @Environment(AppModel.self) private var model
    let itemId: String
    let versions: [MediaVersion]
    @Binding var selection: String?
    @State private var isOpen = false

    var body: some View {
        if versions.count > 1 {
            DetailCircleButton(
                systemName: "square.stack.3d.up", tint: selection != nil ? Theme.Colors.accent : Theme.Colors.textPrimary,
                caption: tr("Version"), help: tr("Choose the file to play")
            ) { isOpen.toggle() }
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                VersionPopover(versions: versions, selectedId: model.playedVersion(of: itemId, chosen: selection) ?? versions.first?.id) { id in
                    selection = id
                    VersionMemory.save(id == versions.first?.id ? nil : id, itemId: itemId, account: model.account)
                    isOpen = false
                }
            }
            .transition(.opacity)
        }
    }
}

/// List of the files of an item, in the style of the tracks window.
struct VersionPopover: View {
    let versions: [MediaVersion]
    let selectedId: String?
    let onSelect: (String) -> Void

    private static let visibleRows = 5
    private static let rowHeight: CGFloat = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Version").font(.headline).padding(.horizontal, 12).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                        row(version, position: index, isSelected: version.id == selectedId)
                    }
                }
            }
            .frame(height: CGFloat(min(versions.count, Self.visibleRows)) * (Self.rowHeight + 2) - 2)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(width: 340)
    }

    private func row(_ version: MediaVersion, position: Int, isSelected: Bool) -> some View {
        Button { onSelect(version.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.caption.bold()).opacity(isSelected ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(VersionText.title(version, position: position)).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
                    Text(VersionText.details(version)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.primary.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
