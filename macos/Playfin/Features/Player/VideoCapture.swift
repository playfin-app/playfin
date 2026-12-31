import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// Picture of the video as mpv draws it: 8 bits per colour (BGRA), or 16 (RGBA) when it is shown in HDR.
struct CapturedFrame: Sendable {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let pixels: Data
    /// Colours of real HDR (BT.2100 PQ): on a display without HDR, mpv has already converted them.
    let isHDR: Bool

    /// Ready to be saved. An HDR video is converted to the colours of an ordinary picture: shown as it is anywhere else,
    /// it would look grey.
    func image() -> CGImage? {
        let info = isHDR
            ? CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue // RGBA
            : CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue // BGRA
        let space = CGColorSpace(name: isHDR ? CGColorSpace.itur_2100_PQ : CGColorSpace.sRGB)
        guard width > 0, height > 0, let space, let provider = CGDataProvider(data: pixels as CFData),
              let raw = CGImage(
                  width: width, height: height, bitsPerComponent: isHDR ? 16 : 8, bitsPerPixel: isHDR ? 64 : 32,
                  bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        guard isHDR else { return raw }
        let picture = CIImage(cgImage: raw, options: [.toneMapHDRtoSDR: true])
        return CIContext().createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

/// Files of the pictures taken in the player.
enum CaptureFile {
    /// Pictures ▸ Playfin.
    static var folder: URL {
        AppPaths.isRunningTests
            ? AppPaths.testRoot.appendingPathComponent("Pictures", isDirectory: true)
            : FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Playfin", isDirectory: true)
    }

    /// "Alone - S3 E1 - 0.12.34": what the title of an item may contain is not always allowed in the name of a file.
    static func name(title: String, seconds: Double) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let clean = title.components(separatedBy: forbidden).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let time = formatPlayerTime(seconds).replacingOccurrences(of: ":", with: ".")
        return "\(clean.isEmpty ? "Playfin" : String(clean.prefix(120))) - \(time)"
    }

    /// Never writes over another picture: the same instant can be taken twice.
    static func save(_ image: CGImage, name: String, in folder: URL = folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        for number in 1...1000 {
            let url = folder.appendingPathComponent(number == 1 ? "\(name).png" : "\(name) (\(number)).png")
            do {
                try (png as Data).write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

/// Short message at the top of the player.
struct PlayerNotice: Equatable {
    var id = UUID()
    let text: String
    let systemImage: String
    /// Shown in the Finder by a click.
    var file: URL?
}

struct PlayerNoticeView: View {
    let notice: PlayerNotice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.systemImage)
            Text(notice.text).lineLimit(2)
            if let file = notice.file {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .underline()
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(GlassCapsule())
        .frame(maxWidth: 560)
    }
}
