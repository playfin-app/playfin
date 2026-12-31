import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Picture of a playlist: the photo chosen for it, otherwise the covers of its first titles.
///
/// The server also makes a picture from the covers, but only once: with the first title added (repeated four times), and
/// it does not change when others join it. The app therefore puts the covers together itself, always up to date.
enum PlaylistPicture: Equatable {
    case photo(URL)
    case covers

    /// A picture made by the server is exactly square. A photo sent by the app never is (see `PlaylistPhoto`), and one
    /// chosen on the website hardly ever: this tells them apart on every Mac, without anything to remember.
    static func isPhoto(aspectRatio: Double?) -> Bool {
        guard let aspectRatio, aspectRatio > 0 else { return false }
        return abs(aspectRatio - 1) > 0.0005
    }
}

/// A photo ready to be the picture of a playlist.
enum PlaylistPhoto {
    static let maxPixels = 1000

    /// JPEG of a reasonable size. Encoded again from the pixels: the place and the date a photo keeps inside (GPS) do not
    /// leave the Mac. Nil if this is not an image.
    static func prepare(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels
              ] as CFDictionary) else { return nil }
        // A square photo is made one pixel taller: see `PlaylistPicture.isPhoto`.
        let size = CGSize(width: image.width, height: image.width == image.height ? image.height + 1 : image.height)
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        // JPEG has no transparency: white under a cut-out image rather than black.
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let output = NSMutableData()
        guard let drawn = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, drawn, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// Photos kept on this Mac, for the accounts that may not change a picture on the server. One folder, one file per
/// playlist; the name changes with the photo, so that the image cache never shows the old one.
enum PlaylistPhotoStore {
    static var folder: URL { AppPaths.supportDirectory.appendingPathComponent("PlaylistPhotos", isDirectory: true) }

    /// Letters and digits only: the identifiers come from the server, they must not leave the folder.
    private static func prefix(_ owner: String, _ playlistId: String) -> String {
        let clean = { (text: String) in String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }) }
        return "\(clean(owner))_\(clean(playlistId))_"
    }

    static func photo(of playlistId: String, owner: String) -> URL? {
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return files?.first { $0.lastPathComponent.hasPrefix(prefix(owner, playlistId)) }
    }

    static func save(_ jpeg: Data, for playlistId: String, owner: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(prefix(owner, playlistId) + UUID().uuidString + ".jpg")
        try jpeg.write(to: file, options: .atomic)
        remove(for: playlistId, owner: owner, except: file)
    }

    static func remove(for playlistId: String, owner: String, except kept: URL? = nil) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix(owner, playlistId)) && file.lastPathComponent != kept?.lastPathComponent {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension AppModel {
    /// Server and user: the photos of a profile are not those of another.
    private var photoOwner: String? { client?.sessionInfo().map { $0.serverId + $0.userId } }

    func picture(of playlist: Movie) -> PlaylistPicture {
        _ = listsRevision // read again after each change
        let known = movie(id: playlist.id) ?? playlist
        if let url = localPhoto(of: playlist.id) { return .photo(url) }
        if PlaylistPicture.isPhoto(aspectRatio: known.primaryImageAspectRatio), known.imageTag(.primary) != nil,
           let url = imageURL(known, .primary, height: 600) { return .photo(url) }
        return .covers
    }

    private func localPhoto(of playlistId: String) -> URL? {
        if let cached = playlistPhotos[playlistId] { return cached.url }
        let url = photoOwner.flatMap { PlaylistPhotoStore.photo(of: playlistId, owner: $0) }
        playlistPhotos[playlistId] = CachedPhoto(url: url)
        return url
    }

    struct CachedPhoto { let url: URL? }

    /// Covers of the first titles of a playlist, at most four different ones (the episodes of a series share one).
    func loadCovers(of playlistId: String) async {
        guard let client, !isServerUnreachable else { return }
        let entries = await Self.coverRequests.run { try? await client.playlistEntries(playlistId: playlistId, limit: 24) }
        guard let entries, self.client === client else { return }
        var seen = Set<String>()
        let covers = entries.compactMap { entry -> URL? in
            guard entry.item.imageTag(.primary) != nil, let url = imageURL(entry.item, .primary, height: 400) else { return nil }
            return seen.insert(ImageCache.cacheKey(for: url)).inserted ? url : nil
        }
        let first = Array(covers.prefix(4))
        if playlistCovers[playlistId] != first { playlistCovers[playlistId] = first }
    }

    /// A page of playlists asks for all its covers at once: a few at a time.
    private static let coverRequests = RequestGate(limit: 3)

    /// Gives a photo to a playlist: on the server for an administrator, otherwise on this Mac. Returns the message to
    /// show if it failed.
    func setPhoto(_ data: Data, of playlistId: String) async -> String? {
        guard let jpeg = await Task.detached(operation: { PlaylistPhoto.prepare(data) }).value else { return "This file is not a readable image." }
        await loadListRights()
        guard let owner = photoOwner else { return nil }
        guard listRights?.pictures == true else {
            do {
                try PlaylistPhotoStore.save(jpeg, for: playlistId, owner: owner)
            } catch {
                return "The photo could not be saved on this Mac."
            }
            playlistPhotos[playlistId] = nil
            listsRevision &+= 1
            return nil
        }
        let text = jpeg.base64EncodedString()
        return await changePicture(of: playlistId, owner: owner) { try await $0.setPlaylistPicture(playlistId: playlistId, jpegBase64: text) }
    }

    /// Back to the covers.
    func removePhoto(of playlistId: String) async -> String? {
        await loadListRights()
        guard let owner = photoOwner else { return nil }
        guard listRights?.pictures == true else {
            PlaylistPhotoStore.remove(for: playlistId, owner: owner)
            playlistPhotos[playlistId] = nil
            listsRevision &+= 1
            return nil
        }
        return await changePicture(of: playlistId, owner: owner) { try await $0.removePlaylistPicture(playlistId: playlistId) }
    }

    /// The playlist was deleted: its photo on this Mac goes with it.
    func forgetPhoto(of playlistId: String) {
        if let owner = photoOwner { PlaylistPhotoStore.remove(for: playlistId, owner: owner) }
        playlistPhotos[playlistId] = nil
        playlistCovers[playlistId] = nil
    }

    private func changePicture(
        of playlistId: String, owner: String, _ change: @escaping @MainActor (JellyfinClient) async throws -> Void
    ) async -> String? {
        await changeList(.playlist) { client in
            try await change(client)
            // One kept on this Mac before would hide the one of the server.
            PlaylistPhotoStore.remove(for: playlistId, owner: owner)
            self.playlistPhotos[playlistId] = nil
            if let fresh = try? await client.itemDetails(itemId: playlistId) { self.remember([fresh], from: client) }
        }
    }
}

/// Picture of a playlist, square. Used by its card and its page.
struct PlaylistArtwork: View {
    @Environment(AppModel.self) private var model
    let playlist: Movie

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                switch model.picture(of: playlist) {
                case .photo(let url): tile(url)
                case .covers: collage(model.playlistCovers[playlist.id] ?? [])
                }
            }
            .clipped()
            .task(id: model.listsRevision) { await model.loadCovers(of: playlist.id) }
    }

    /// One cover fills the picture, two share it, three leave the larger half to the first, four make a square.
    @ViewBuilder
    private func collage(_ covers: [URL]) -> some View {
        switch covers.count {
        case 0:
            Theme.Colors.surface.overlay(
                Image(systemName: "list.bullet").font(.system(size: 32)).foregroundStyle(Theme.Colors.textTertiary)
            )
        case 1: tile(covers[0])
        case 2: HStack(spacing: 1) { tile(covers[0]); tile(covers[1]) }
        case 3: HStack(spacing: 1) { tile(covers[0]); VStack(spacing: 1) { tile(covers[1]); tile(covers[2]) } }
        default:
            VStack(spacing: 1) {
                HStack(spacing: 1) { tile(covers[0]); tile(covers[1]) }
                HStack(spacing: 1) { tile(covers[2]); tile(covers[3]) }
            }
        }
    }

    private func tile(_ url: URL) -> some View {
        Color.clear
            .overlay { AsyncArtwork(url: url, contentMode: .fill) { Theme.Colors.surface }.artworkAlignment(.top) }
            .clipped()
            .id(url)
    }
}
