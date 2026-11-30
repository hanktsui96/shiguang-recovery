// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum MediaChatChecks {
    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw RecoveryError(message) }
    }

    static func photo(_ name: String, in folder: URL, year: Int?) throws {
        let file = folder.appendingPathComponent(name)
        let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.25, green: 0.66, blue: 0.78, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let date = year.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "\($0):03:25 12:00:00"]] }
        CGImageDestinationAddImage(dest, context.makeImage()!, date as CFDictionary?)
        try require(CGImageDestinationFinalize(dest), "CGImageDestinationFinalize(dest)")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1370000000)], ofItemAtPath: file.path)
    }

    static func make(_ folder: URL, name: String) throws -> RecoveryConfig {
        let photos = folder.appendingPathComponent("recup_dir.1", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let source = RecoveryDisk(device: "disk1051", mediaName: name, size: 2_000_000, blockSize: 512,
                                  partitionUUIDs: [UUID().uuidString], volumes: [], spansMultipleDisks: false)
        let job = RecoveryConfig(id: UUID().uuidString, createdAt: Date(), ownerUID: getuid(), source: RecoverySource(disk: source),
                                 jobPath: folder.path, photos: true, videos: true, keepBroken: false)
        try JobFiles.write(job, to: job.configURL)
        return job
    }

    static func prepare(in base: URL) throws -> [RecoveryConfig] {
        let first = try make(base.appendingPathComponent("Recovered A", isDirectory: true), name: "Archive USB A")
        let second = try make(base.appendingPathComponent("Recovered B", isDirectory: true), name: "Archive USB B")
        let photos = first.jobURL.appendingPathComponent("recup_dir.1", isDirectory: true)
        try photo("f2013-memory.jpg", in: photos, year: 2013)
        try photo("f2015-new.jpg", in: photos, year: 2015)
        try photo("f-without-camera-date.jpg", in: photos, year: nil)
        try photo("t2013-thumbnail.jpg", in: photos, year: 2013)
        try photo("f2014-school.jpg", in: second.jobURL.appendingPathComponent("recup_dir.1"), year: 2014)
        let originals = base.appendingPathComponent("Mounted source", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try photo("trip-2013.jpg", in: originals, year: 2013)
        let nested = originals.appendingPathComponent("拾光恢復結果")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try photo("recovery-copy.jpg", in: nested, year: 2013)
        try FileManager.default.createSymbolicLink(at: originals.appendingPathComponent("f-linked.jpg"),
                                                   withDestinationURL: photos.appendingPathComponent("f2013-memory.jpg"))
        return [first, second]
    }

    static func fixtureDisk(_ base: URL) throws -> (RecoveryDisk, String) {
        let volumeName = "Chat-QA-" + String(UUID().uuidString.prefix(7))
        let image = base.appendingPathComponent("mounted.dmg")
        let mount = base.appendingPathComponent("Mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let create = try Commands.run("/usr/bin/hdiutil", ["create", "-quiet", "-fs", "HFS+", "-format", "UDRO", "-volname", volumeName,
                                                            "-srcfolder", base.appendingPathComponent("Mounted source").path, image.path])
        guard create.status == 0 else { throw RecoveryError(create.text) }
        let result = try Commands.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, "-plist", image.path])
        guard let data = try PropertyListSerialization.propertyList(from: result.data, format: nil) as? [String: Any],
              let entities = data["system-entities"] as? [[String: Any]], let whole = entities.first?["dev-entry"] as? String,
              let volume = entities.first(where: { $0["mount-point"] as? String == mount.path }),
              let dev = volume["dev-entry"] as? String else { throw RecoveryError(result.text) }
        let slice = DiskVolume(device: URL(fileURLWithPath: dev).lastPathComponent, name: volumeName, mountPoint: mount.path, encrypted: false, filesystem: "HFS+")
        return (RecoveryDisk(device: URL(fileURLWithPath: whole).lastPathComponent, mediaName: volumeName, size: 2_000_000, blockSize: 512,
                             partitionUUIDs: ["TEST-MOUNT"], volumes: [slice], spansMultipleDisks: false), whole)
    }

    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "--prepare" {
            let jobs = try prepare(in: URL(fileURLWithPath: args[2], isDirectory: true))
            jobs.forEach { print($0.jobPath) }
            return
        }
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent("ShiguangChat-" + UUID().uuidString)
        let jobs = try prepare(in: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let (disk, dev) = try fixtureDisk(base)
        defer { _ = try? Commands.run("/usr/bin/hdiutil", ["detach", dev]) }
        let turns = [MediaChatTurn(role: "user", text: "哪個磁盤有2013年的照片？")]
        let intent = MediaChatIntent(action: .search, kind: .photo, scope: .all, fromYear: 2013, toYear: 2013,
                                     disk: "", keyword: "", reply: "")
        var query = MediaLibraryQuery(intent, conversation: turns)!
        if args.count == 3 && args[1] == "--ollama", let client = LocalVisionClient(port: args[2]) {
            let models = try await client.chatModels()
            try require(models.contains("gemma3:4b"), "models.contains(\"gemma3:4b\")")
            let response = try await client.mediaChat(turns, model: "gemma3:4b", language: "zh-Hans")
            try require(response.action == .search && response.kind == .photo, "Gemma did not route the date lookup to a photo search")
            query = MediaLibraryQuery(response, conversation: turns)!
            try require(query.scope == .all && query.keyword.isEmpty && query.disk.isEmpty &&
                        query.fromYear == 2013 && query.toYear == 2013, "Gemma query did not cover all sources for 2013")
            let reply = try await client.mediaChat([MediaChatTurn(role: "user", text: "你好，请介绍一下你可以做什么。")],
                                                  model: "gemma3:4b", language: "zh-Hans")
            try require(!reply.isLookup(for: "你好，请介绍一下你可以做什么。") && !reply.reply.isEmpty,
                        "A general chat reply may not trigger a library scan")
            print("PASS local Gemma chat and structured multilingual-library search intent")
        }
        let report = try await MediaLibrarySearch.search(query, jobs: jobs, disks: [disk])
        let groups = report.groups
        try require(groups.count == 2 && report.matches == 2 && report.unknownDates == 1, "groups.count == 2 && report.matches == 2 && report.unknownDates == 1 got \(groups.count)/\(report.matches)/\(report.unknownDates)/\(report.unreadable)")
        try require(groups[0].location.name == "Archive USB A" && groups[0].location.origin == .recovered, "groups[0].location.name == \"Archive USB A\" && groups[0].location.origin == .recovered")
        try require(groups[0].files.first?.media.name == "f2013-memory.jpg" && groups[0].files.first?.date == "2013-03-25", "groups[0].files.first?.media.name == \"f2013-memory.jpg\" && groups[0].files.first?.date == \"2013-03-25\"")
        try require(groups[1].location.origin == .mounted && groups[1].files.first?.media.name == "trip-2013.jpg", "groups[1].location.origin == .mounted && groups[1].files.first?.media.name == \"trip-2013.jpg\"")
        let history = try await MediaLibrarySearch.search(MediaLibraryQuery(intent, conversation: turns, limit: .recovered)!,
                                                         jobs: jobs, disks: [disk])
        try require(history.matches == 1 && history.groups.first?.location.origin == .recovered, "history.matches == 1 && history.groups.first?.location.origin == .recovered")
        let names = [MediaChatTurn(role: "user", text: "Find 2013 photos on Archive USB A by filename memory")]
        let narrowed = MediaChatIntent(action: .search, kind: .photo, scope: .all, fromYear: 2013, toYear: 2013,
                                        disk: "Archive USB A", keyword: "memory", reply: "")
        let filtered = try await MediaLibrarySearch.search(MediaLibraryQuery(narrowed, conversation: names)!, jobs: jobs, disks: [disk])
        try require(filtered.matches == 1 && filtered.locationsChecked == 1, "filtered.matches == 1 && filtered.locationsChecked == 1")

        // A result root on an unmounted disk stays excluded even if the mountpoint still exists.
        let detached = try Commands.run("/usr/bin/hdiutil", ["detach", dev])
        try require(detached.status == 0, "detached.status == 0")
        let noDisk = try await MediaLibrarySearch.search(query, jobs: jobs, disks: [disk])
        try require(noDisk.matches == 1 && noDisk.unreadable == 1, "noDisk.matches == 1 && noDisk.unreadable == 1")
        print("PASS recovery and original media, source groups, verified capture dates, scope, filename/disk filters, skipped symlinks/recovery copies and detached mount")
    }
}
