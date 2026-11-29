// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import ImageIO

enum PhotoDecoder {
    static func isCurrentFile(_ item: RecoveredMedia) -> Bool {
        guard let values = try? item.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true &&
            Int64(values.fileSize ?? -1) == item.size &&
            abs((values.contentModificationDate ?? .distantPast).timeIntervalSince1970 - item.modified.timeIntervalSince1970) < 0.002
    }

    static func isSonyRAW(_ url: URL) -> Bool { ["sr2", "arw"].contains(url.pathExtension.lowercased()) }

    private static func source(_ url: URL, hint: String? = nil) -> CGImageSource? {
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let hint { options[kCGImageSourceTypeIdentifierHint] = hint }
        return CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary)
    }

    private static func properties(_ source: CGImageSource) -> [CFString: Any]? {
        CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any]
    }

    static func properties(for item: RecoveredMedia) -> [CFString: Any]? {
        guard isCurrentFile(item) else { return nil }
        let native = source(item.url).flatMap { properties($0) }
        // PhotoRec 7.2 can name modern Sony ARW content .sr2. Keep genuine SR2
        // decoding first; select the ARW decoder only when native metadata fails.
        if isSonyRAW(item.url), (native?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0 <= 0,
           let arw = source(item.url, hint: "com.sony.arw-raw-image"), let decoded = properties(arw),
           (decoded[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0 > 0 { return decoded }
        return native
    }

    static func thumbnail(for item: RecoveredMedia, maxPixelSize: Int) -> CGImage? {
        guard isCurrentFile(item) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(4096, maxPixelSize))
        ]
        if let native = source(item.url), let image = CGImageSourceCreateThumbnailAtIndex(native, 0, options as CFDictionary) { return image }
        if isSonyRAW(item.url), let arw = source(item.url, hint: "com.sony.arw-raw-image") {
            return CGImageSourceCreateThumbnailAtIndex(arw, 0, options as CFDictionary)
        }
        return nil
    }
}

// Bound concurrent RAW decoding so a gallery of large files does not launch
// hundreds of full-size decoders at once.
actor PhotoRenderer {
    static let shared = PhotoRenderer()
    func thumbnail(for item: RecoveredMedia, maxPixelSize: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { PhotoDecoder.thumbnail(for: item, maxPixelSize: maxPixelSize) }
    }
}
