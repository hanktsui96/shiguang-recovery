// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import ImageIO

struct PhotoFacts: Codable {
    var size: Int64
    var modified: Double
    var width: Int
    var height: Int
    var date: String?
    var dateSource: String?
    var year: Int? { date.flatMap { Int($0.prefix(4)) } }
    func valid(for item: RecoveredMedia) -> Bool { size == item.size && abs(modified - item.modified.timeIntervalSince1970) < 0.002 }
}

struct PhotoCatalog: Codable {
    var version = 1
    var files: [String: PhotoFacts] = [:]
    func facts(for item: RecoveredMedia) -> PhotoFacts? {
        guard let value = files[item.id], value.valid(for: item) else { return nil }
        return value
    }
    static func read(_ job: URL) -> PhotoCatalog {
        guard let data = try? Data(contentsOf: job.appendingPathComponent("相片日期索引.json")), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    static func normalizedDate(_ value: String, currentYear: Int = Calendar.current.component(.year, from: Date())) -> String? {
        // Camera metadata only. Do not infer capture dates from recovery mtimes.
        let text = String(value.prefix(10)).replacingOccurrences(of: ":", with: "-")
        let fields = text.split(separator: "-")
        guard fields.count == 3, let y = Int(fields[0]), let m = Int(fields[1]), let d = Int(fields[2]), y >= 1900, y <= currentYear + 1 else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = DateComponents(year: y, month: m, day: d)
        guard let date = calendar.date(from: parts), calendar.dateComponents([.year, .month, .day], from: date) == parts else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
    static func inspect(_ item: RecoveredMedia) -> PhotoFacts {
        var facts = PhotoFacts(size: item.size, modified: item.modified.timeIntervalSince1970, width: 0, height: 0)
        guard let values = try? item.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]), values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == item.size,
              abs((values.contentModificationDate ?? .distantPast).timeIntervalSince1970 - item.modified.timeIntervalSince1970) < 0.002,
              let image = CGImageSourceCreateWithURL(item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any] else { return facts }
        facts.width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        facts.height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        for (source, raw) in [("Exif.DateTimeOriginal", exif[kCGImagePropertyExifDateTimeOriginal]), ("Exif.DateTimeDigitized", exif[kCGImagePropertyExifDateTimeDigitized]), ("TIFF.DateTime", tiff[kCGImagePropertyTIFFDateTime])] {
            if let raw = raw as? String, let value = normalizedDate(raw) { facts.date = value; facts.dateSource = source; break }
        }
        return facts
    }
    static func build(_ items: [RecoveredMedia], job: URL, cached: PhotoCatalog) -> PhotoCatalog {
        var result = cached
        for item in items where item.kind == .photo && !item.isThumbnail {
            if result.facts(for: item) != nil { continue }
            result.files[item.id] = autoreleasepool { inspect(item) }
        }
        if let data = try? JSONEncoder().encode(result) { try? data.write(to: job.appendingPathComponent("相片日期索引.json"), options: .atomic) }
        return result
    }
}
