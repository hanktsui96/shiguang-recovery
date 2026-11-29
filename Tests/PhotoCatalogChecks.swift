import Foundation
import ImageIO
import UniformTypeIdentifiers
@main enum Checks {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "catalog" {
            let job = URL(fileURLWithPath: args[2], isDirectory: true)
            guard let state = try? JobFiles.read(RecoveryState.self, from: job.appendingPathComponent("掃描狀態.json")), !state.phase.active,
                  let comparison = ComparisonFiles.read(job) else { throw RecoveryError("Wait for paused scan and available comparison") }
            let items = MediaIndex.read(job).items.filter { $0.kind == .photo && !$0.isThumbnail && comparison.record(for: $0)?.status != "existing" }
            let catalog = PhotoCatalog.build(items, job: job, cached: PhotoCatalog.read(job))
            let years = Dictionary(grouping: items, by: { catalog.facts(for: $0)?.year ?? 0 }).mapValues(\.count)
            print(String(decoding: try JSONEncoder().encode(years), as: UTF8.self))
            return
        }
        precondition(PhotoCatalog.normalizedDate("2011:03:25 12:00:00") == "2011-03-25")
        precondition(PhotoCatalog.normalizedDate("2011:02:30 12:00:00") == nil)
        precondition(PhotoCatalog.normalizedDate("0000:00:00 00:00:00") == nil)
        precondition(PhotoCatalog.normalizedDate("9999:12:31") == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let imageURL = folder.appendingPathComponent("metadata.jpg")
        let context = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let destination = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2011:03:25 12:00:00"]] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: imageURL.path)
        let item = MediaIndex.readFixture(imageURL)
        let facts = PhotoCatalog.inspect(item)
        precondition(facts.date == "2011-03-25" && facts.year == 2011 && facts.width == 20)
        precondition(facts.dateSource == "Exif.DateTimeOriginal")
        let browsed = PhotoCatalog.build([item], job: nil, cached: PhotoCatalog())
        precondition(browsed.facts(for: item)?.year == 2011 && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("相片日期索引.json").path))
        let output = PhotoCatalog.build([item], job: folder, cached: PhotoCatalog())
        precondition(output.facts(for: item)?.date == "2011-03-25")
        precondition(PhotoCatalog.read(folder).facts(for: item)?.date == "2011-03-25")
        // Refresh old RAW metadata caches after the decoder selection changes.
        let rawURL = folder.appendingPathComponent("cache.sr2")
        try FileManager.default.copyItem(at: imageURL, to: rawURL)
        let rawItem = MediaIndex.readFixture(rawURL)
        var old = PhotoCatalog(); old.version = 1
        old.files[rawItem.id] = PhotoFacts(size: rawItem.size, modified: rawItem.modified.timeIntervalSince1970, width: 0, height: 0)
        let migrated = PhotoCatalog.build([rawItem], job: folder, cached: old)
        precondition(migrated.version == 2 && migrated.facts(for: rawItem)?.date == "2011-03-25")
        let missing = folder.appendingPathComponent("no-date.jpg")
        let plain = CGImageDestinationCreateWithURL(missing as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(plain, context.makeImage()!, nil);precondition(CGImageDestinationFinalize(plain))
        precondition(PhotoCatalog.inspect(MediaIndex.readFixture(missing)).date == nil)
        print("PASS: camera date extraction, strict date validation, missing dates stay unknown, recovery mtime is not a capture date, local cache round trip")
    }
}
private extension MediaIndex {
    static func readFixture(_ url: URL) -> RecoveredMedia {
        let values = try! url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return RecoveredMedia(url: url, size: Int64(values.fileSize!), modified: values.contentModificationDate!, kind: .photo, isThumbnail: false, isBroken: false)
    }
}
