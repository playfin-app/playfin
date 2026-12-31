import Foundation

/// File of secrets (tokens, headers): readable only by the user's account and left out of the backups.
enum SecretFile {
    /// Temporary file created directly with permissions 600 (never readable by others, even for a moment), then
    /// renamed over the old one: the file is never half written.
    static func write(_ data: Data, to url: URL) -> Bool {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return false }
        let complete = data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return buffer.isEmpty }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, base + offset, buffer.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        close(descriptor)
        guard complete, rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            return false
        }
        // Not in the backups: a restored Mac signs in again.
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        return true
    }
}

/// JSON file of the app that holds what cannot be found again elsewhere.
enum SavedFile {
    /// `content` nil: there is no file. A damaged one is put aside, not written over by the next save.
    /// Throws if the file is there but cannot be read: nothing must then be saved in its place.
    static func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> (content: T?, wasDamaged: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
        let data = try Data(contentsOf: url)
        if let content = try? JSONDecoder().decode(type, from: data) { return (content, false) }
        try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("damaged-\(UUID().uuidString)"))
        return (nil, true)
    }
}
