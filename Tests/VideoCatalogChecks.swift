// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

@main enum VideoCatalogChecks {
    static func item(_ url: URL) throws -> RecoveredMedia {
        let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return RecoveredMedia(url: url, size: Int64(v.fileSize!), modified: v.contentModificationDate!, kind: .video, isThumbnail: false, isBroken: false)
    }
    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "catalog" {
            let job = URL(fileURLWithPath: args[2], isDirectory: true)
            guard let state = try? JobFiles.read(RecoveryState.self, from: job.appendingPathComponent("掃描狀態.json")), !state.phase.active else { throw RecoveryError("Scan must be paused") }
            let items = MediaIndex.read(job).items.filter { $0.kind == .video }
            let catalog = await VideoCatalog.build(items, job: job, cached: VideoCatalog.read(job))
            let years = Dictionary(grouping: items, by: { catalog.facts(for: $0)?.year ?? 0 }).mapValues(\.count)
            print("Videos", items.count, "years", years)
            return
        }
        let fixture = URL(fileURLWithPath: args[1], isDirectory: true).appendingPathComponent("sample.mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("metadata.mp4")
        try FileManager.default.copyItem(at: fixture, to: copy)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: copy.path)
        let media = try item(copy)
        let before = try SHA256.hash(data: Data(contentsOf: copy))
        let facts = await VideoCatalog.inspect(media)
        precondition(facts.date == "2015-12-31" && facts.year == 2015, "Use the embedded recording date and its timezone")
        precondition(facts.dateSource == "uiso/date")
        let browsed = await VideoCatalog.build([media], job: nil, cached: VideoCatalog())
        precondition(browsed.facts(for: media)?.year == 2015 && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("影片日期索引.json").path))
        let cached = await VideoCatalog.build([media], job: folder, cached: VideoCatalog())
        precondition(cached.facts(for: media)?.date == "2015-12-31")
        precondition(VideoCatalog.read(folder).facts(for: media)?.date == "2015-12-31")
        var changed = media; changed.size += 1
        precondition(cached.facts(for: changed) == nil)
        let fragment = folder.appendingPathComponent("fragment.mpg")
        try Data([0, 0, 1, 0xba, 0]).write(to: fragment)
        let unknown = await VideoCatalog.inspect(try item(fragment))
        precondition(unknown.date == nil, "Never infer recording dates from recovery timestamps")
        precondition(VideoCatalog.normalizedDate("0000-00-00") == nil)
        precondition(VideoCatalog.normalizedDate("2015-02-30") == nil)
        precondition(VideoCatalog.normalizedDate("1904-01-01T00:00:00Z") == nil)
        precondition(VideoCatalog.normalizedDate("1970-01-01T00:00:00Z") == nil)
        let after = try SHA256.hash(data: Data(contentsOf: copy))
        precondition(after == before)
        print("PASS: video embedded dates/timezone, recovery mtime excluded, missing/invalid dates stay unknown, cache invalidation, original unchanged")
    }
}
