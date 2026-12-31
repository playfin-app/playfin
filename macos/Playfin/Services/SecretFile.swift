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
