// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

enum MountedMediaInventory {
    // Visit the shallow folders first. The gallery can use those results
    // while the drive is still seeking through deeper directories.
    @discardableResult static func visit(_ disk: RecoveryDisk, _ accept: (RecoveredMedia) throws -> Void) throws -> Int {
        var unreadable = 0
        for volume in disk.volumes {
            guard let path = volume.mountPoint else { continue }
            let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            var rootStat = stat(), filesystem = statfs()
            guard lstat(root.path, &rootStat) == 0, rootStat.st_mode & S_IFMT == S_IFDIR,
                  statfs(root.path, &filesystem) == 0 else { unreadable += 1; continue }
            let device = withUnsafeBytes(of: filesystem.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let mount = withUnsafeBytes(of: filesystem.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            guard device == "/dev/" + volume.device, mount == root.path else { unreadable += 1; continue }
            var level = [root]
            while !level.isEmpty {
                var subdirectories: [URL] = []
                for folder in level {
                    try Task.checkCancellation()
                    unreadable += try visitDirectory(folder, device: rootStat.st_dev,
                                                     subdirectories: &subdirectories, accept: accept)
                }
                level = subdirectories
            }
            // An unplug during iteration can make a mount path resolve to an
            // empty directory on another disk. Discard that inventory.
            var end = stat()
            guard lstat(root.path, &end) == 0, end.st_dev == rootStat.st_dev, end.st_ino == rootStat.st_ino else {
                throw RecoveryError("來源磁碟已卸載。")
            }
        }
        return unreadable
    }

    private static func visitDirectory(_ folder: URL, device: dev_t, subdirectories: inout [URL],
                                       accept: (RecoveredMedia) throws -> Void) throws -> Int {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return 1 }
        var directory = stat()
        guard fstat(fd, &directory) == 0, directory.st_dev == device, let listing = fdopendir(fd) else {
            close(fd)
            return 1
        }
        defer { closedir(listing) }
        var unreadable = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(listing) else { return unreadable + (errno == 0 ? 0 : 1) }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) }
            }
            guard let name, !name.hasPrefix(".") else { continue }
            let type = Int32(entry.pointee.d_type)
            guard type == DT_REG || type == DT_DIR || type == DT_UNKNOWN else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            let photo = MediaIndex.photoExtensions.contains(ext), video = MediaIndex.videoExtensions.contains(ext)
            if type == DT_REG && !photo && !video { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { unreadable += 1; continue }
            guard info.st_dev == device else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                let child = folder.appendingPathComponent(name, isDirectory: true)
                if (try? child.resourceValues(forKeys: [.isPackageKey]).isPackage) != true { subdirectories.append(child) }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, photo || video else { continue }
            let url = folder.appendingPathComponent(name)
            guard ext != "ts" || MediaIndex.isTransportStream(url), ext != "dat" || MediaIndex.isVCD(url) else { continue }
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
            try accept(RecoveredMedia(url: url, size: info.st_size, modified: Date(timeIntervalSince1970: modified),
                                      kind: photo ? .photo : .video, isThumbnail: false, isBroken: false))
        }
    }
}

struct RecoveryCandidate: Codable, Identifiable, Hashable {
    struct Run: Codable, Hashable { let offset, length: Int64 }
    let name: String
    let size: Int64
    let time: Int64
    let sample, digest: String
    let runs: [Run]

    var id: String { "\(runs.first?.offset ?? 0):\(size):\(name)" }
    var fileExtension: String { URL(fileURLWithPath: name).pathExtension.lowercased() }
    var date: Date? { time > 0 && time < 32_503_680_000 ? Date(timeIntervalSince1970: Double(time)) : nil }
    var canPreview: Bool { kind == .photo && (1...64 * 1024 * 1024).contains(size) }
    var kind: MediaKind? {
        if MediaIndex.photoExtensions.contains(fileExtension) { return .photo }
        if MediaIndex.videoExtensions.contains(fileExtension) { return .video }
        return nil
    }

    func isValid(for config: RecoveryConfig) -> Bool {
        guard size > 0, name.utf8.count <= 128, !name.hasPrefix("."),
              name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                     (97...122).contains($0) || [45, 46, 95].contains($0) }),
              validSHA256(sample), digest.isEmpty || validSHA256(digest),
              (1...8192).contains(runs.count), let kind,
              (kind == .photo && config.photos) || (kind == .video && config.videos) else { return false }
        var remaining = size
        for run in runs {
            guard run.offset >= 0, run.offset <= config.source.size,
                  run.length > 0, run.length <= remaining, run.length <= config.source.size - run.offset else { return false }
            remaining -= run.length
        }
        return remaining == 0
    }

    private func validSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct CatalogTransfer: Codable {
    let destination: URL?
    let candidates: Set<String>
    var isPreview: Bool { destination == nil }
}

struct CatalogReceipt: Codable {
    let destination: URL?
    var recovered: Set<String> = []
    var error: String?
    var remount: String?
}

enum RecoveryCatalog {
    struct OriginalMediaIndex: Codable {
        let diskID: String
        let items: [RecoveredMedia]
        let incomplete: Bool
    }

    struct JournalCursor: Equatable {
        fileprivate let device: dev_t
        fileprivate let inode: ino_t
        fileprivate let offset: UInt64
    }

    struct JournalUpdate {
        let cursor: JournalCursor?
        let reset: Bool
        let records: [RecoveryCandidate]
    }

    static func journal(_ config: RecoveryConfig) -> URL { config.jobURL.appendingPathComponent("candidates.jsonl") }
    private static func originalMediaIndex(_ config: RecoveryConfig) -> URL { config.jobURL.appendingPathComponent("existing-media.json") }
    static func readOriginalMedia(_ config: RecoveryConfig, diskID: String) throws -> OriginalMediaIndex? {
        let location = originalMediaIndex(config)
        guard FileManager.default.fileExists(atPath: location.path) else { return nil }
        let saved = try JSONDecoder().decode(OriginalMediaIndex.self, from: Data(contentsOf: location))
        return saved.diskID == diskID ? saved : nil
    }
    static func requestURL(_ id: UUID, in config: RecoveryConfig) -> URL { config.jobURL.appendingPathComponent("transfer-\(id).json") }
    static func receiptURL(_ id: UUID, in config: RecoveryConfig) -> URL { config.jobURL.appendingPathComponent("receipt-\(id).json") }

    static func prepareScan(_ config: RecoveryConfig, live: RecoveryDisk?, resume: Bool, shouldStop: () -> Bool) throws {
        if resume {
            try trimIncompleteRecord(journal(config))
        }
        var sizes = Set<Int64>()
        let snapshot = originalMediaIndex(config)
        if let live, live.volumes.contains(where: { $0.mountPoint != nil }),
           !resume || !FileManager.default.fileExists(atPath: snapshot.path) {
            var items: [RecoveredMedia] = []
            let unreadable = try MountedMediaInventory.visit(live) {
                if shouldStop() { throw CancellationError() }
                if !resume { sizes.insert($0.size) }
                items.append($0)
            }
            let data = try JSONEncoder().encode(OriginalMediaIndex(diskID: live.id, items: items, incomplete: unreadable > 0))
            try data.write(to: snapshot, options: .atomic)
        }
        guard !resume else { return }
        let sorted = sizes.sorted().map { UInt64($0).littleEndian }
        try sorted.withUnsafeBytes {
            try Data($0).write(to: config.jobURL.appendingPathComponent("existing-sizes.bin"), options: .atomic)
        }
    }

    private static func trimIncompleteRecord(_ url: URL) throws {
        let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        if fd == -1 && errno == ENOENT { return }
        guard fd >= 0 else { throw catalogPOSIX() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_uid == getuid() else {
            throw RecoveryError("候選索引不符。")
        }
        let end = try file.seekToEnd()
        guard end > 0 else { return }
        let begin = end > 1_048_576 ? end - 1_048_576 : 0
        try file.seek(toOffset: begin)
        let tail = try file.readToEnd() ?? Data()
        guard let newline = tail.lastIndex(of: 10) else {
            if begin == 0 { try file.truncate(atOffset: 0); return }
            throw RecoveryError("候選索引尾端損壞。")
        }
        let validEnd = begin + UInt64(tail.distance(from: tail.startIndex, to: newline) + 1)
        if validEnd < end { try file.truncate(atOffset: validEnd) }
    }

    static func read(_ config: RecoveryConfig, selected: Set<String>? = nil) throws -> [RecoveryCandidate] {
        try readUpdate(config, after: nil, selected: selected).records
    }

    static func readUpdate(_ config: RecoveryConfig, after previous: JournalCursor?,
                           selected: Set<String>? = nil) throws -> JournalUpdate {
        let fd = open(journal(config).path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd == -1 && errno == ENOENT { return JournalUpdate(cursor: nil, reset: previous != nil, records: []) }
        guard fd >= 0 else { throw catalogPOSIX() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_uid == config.ownerUID, status.st_size >= 0 else {
            throw RecoveryError("候選索引不符。")
        }
        let end = UInt64(status.st_size)
        let canContinue = previous.map { $0.device == status.st_dev && $0.inode == status.st_ino && $0.offset <= end } ?? false
        var position = canContinue ? previous?.offset ?? 0 : 0
        if position > 0 { try file.seek(toOffset: position) }
        var partial = Data()
        var result: [RecoveryCandidate] = []
        var offsets: [String: Int] = [:]
        let decoder = JSONDecoder()
        func add(_ line: Data) {
            guard let item = try? decoder.decode(RecoveryCandidate.self, from: line), item.isValid(for: config),
                  selected?.contains(item.id) ?? true else { return }
            if let offset = offsets[item.id] { result[offset] = item }
            else {
                offsets[item.id] = result.count
                result.append(item)
            }
        }
        while position < end {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: Int(min(262_144, end - position))), !chunk.isEmpty else { break }
            position += UInt64(chunk.count)
            var start = chunk.startIndex
            while let end = chunk[start...].firstIndex(of: 10) {
                if partial.isEmpty { add(chunk[start..<end]) }
                else {
                    partial.append(chunk[start..<end])
                    add(partial)
                    partial.removeAll(keepingCapacity: true)
                }
                start = chunk.index(after: end)
            }
            partial.append(chunk[start...])
            guard partial.count <= 1_048_576 else { throw RecoveryError("候選索引包含損壞的記錄。") }
        }
        // A writer may be between writes. Pick up again at the last complete line.
        let cursor = JournalCursor(device: status.st_dev, inode: status.st_ino, offset: position - UInt64(partial.count))
        return JournalUpdate(cursor: cursor, reset: !canContinue, records: result)
    }

    private struct MatchKey: Hashable { let size: Int64; let sample: String }

    static func existingMatches(_ candidates: [RecoveryCandidate], on expected: RecoveryDisk) throws -> Set<String> {
        let comparable = candidates.filter { !$0.digest.isEmpty }
        guard !comparable.isEmpty else { return [] }
        let wanted = Dictionary(grouping: comparable) { MatchKey(size: $0.size, sample: $0.sample) }
        let sizes = Set(wanted.keys.map(\.size))
        var found = Set<String>()
        let disk = try DiskInventory.resolve(expected)
        try MountedMediaInventory.visit(disk) { item in
            guard sizes.contains(item.size) else { return }
            let fd = open(item.url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var start = stat(), end = stat()
            guard fstat(fd, &start) == 0, item.matchesFile(start),
                  let sample = try? sampleHash(size: item.size, read: { try preadChunk(fd, offset: $0, count: $1) }),
                  let choices = wanted[MatchKey(size: item.size, sample: sample)]?.filter({ !found.contains($0.id) }),
                  !choices.isEmpty else { return }
            var sha = SHA256(), cursor: Int64 = 0
            while cursor < item.size {
                try Task.checkCancellation()
                let n = Int(min(1_048_576, item.size - cursor))
                guard let data = try? preadChunk(fd, offset: cursor, count: n) else { return }
                sha.update(data: data)
                cursor += Int64(n)
            }
            guard fstat(fd, &end) == 0, item.matchesFile(end), start.st_ino == end.st_ino,
                  start.st_ctimespec.tv_sec == end.st_ctimespec.tv_sec, start.st_ctimespec.tv_nsec == end.st_ctimespec.tv_nsec else { return }
            let digest = hex(sha.finalize())
            found.formUnion(choices.filter { $0.digest == digest }.map(\.id))
        }
        return found
    }

    static func totalBytes(_ items: [RecoveryCandidate]) throws -> Int64 {
        try items.reduce(0) { total, item in
            let (next, overflow) = total.addingReportingOverflow(item.size)
            guard !overflow else { throw RecoveryError("選取的檔案總大小超出限制。") }
            return next
        }
    }

    static func restore(_ item: RecoveryCandidate, from source: CatalogReader, into directory: Int32) throws {
        try source.verifySample(item)
        let temporary = ".shiguang-\(UUID().uuidString).partial"
        let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw catalogPOSIX() }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var committed = false
        defer {
            try? output.close()
            if !committed { unlinkat(directory, temporary, 0) }
        }
        var sha = SHA256()
        for run in item.runs {
            var written: Int64 = 0
            while written < run.length {
                let chunk = try source.readPhysical(offset: run.offset + written, count: Int(min(1_048_576, run.length - written)))
                if !item.digest.isEmpty { sha.update(data: chunk) }
                try output.write(contentsOf: chunk)
                written += Int64(chunk.count)
            }
        }
        guard item.digest.isEmpty || hex(sha.finalize()) == item.digest else { throw RecoveryError("來源資料已變更。") }
        if let date = item.date {
            var times = [timeval(tv_sec: time_t(date.timeIntervalSince1970), tv_usec: 0),
                         timeval(tv_sec: time_t(date.timeIntervalSince1970), tv_usec: 0)]
            times.withUnsafeMutableBufferPointer { _ = futimes(fd, $0.baseAddress) }
        }
        try output.synchronize()
        try output.close()
        let name = item.name as NSString
        var number = 1
        while true {
            let finalName = number == 1 ? item.name : "\(name.deletingPathExtension) (\(number)).\(name.pathExtension)"
            if renameatx_np(directory, temporary, directory, finalName, UInt32(RENAME_EXCL)) == 0 {
                committed = true
                return
            }
            let cause = errno
            guard cause == EEXIST else { throw catalogPOSIX(cause) }
            number += 1
        }
    }

    fileprivate static func sampleHash(size: Int64, read: (Int64, Int) throws -> Data) throws -> String {
        let n = Int(min(size, 4096))
        let tail = size - Int64(n)
        var sha = SHA256()
        for offset in [0, tail / 2, tail] { sha.update(data: try read(offset, n)) }
        return hex(sha.finalize())
    }
}

struct CatalogReader {
    let descriptor: Int32
    let sourceSize: Int64
    let sectorSize: Int64

    func readPhysical(offset: Int64, count: Int) throws -> Data {
        guard count > 0, offset >= 0, offset <= sourceSize, Int64(count) <= sourceSize - offset,
              sectorSize > 0, sectorSize <= 65_536 else { throw RecoveryError("候選資料範圍不符。") }
        let start = offset - offset % sectorSize
        let end = offset + Int64(count)
        let padding = (sectorSize - end % sectorSize) % sectorSize
        let roundedEnd = end + min(padding, sourceSize - end)
        let data = try preadChunk(descriptor, offset: start, count: Int(roundedEnd - start))
        let begin = Int(offset - start)
        return data.subdata(in: begin..<(begin + count))
    }

    func read(_ item: RecoveryCandidate, offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset <= item.size, Int64(count) <= item.size - offset else { throw RecoveryError("候選資料範圍不符。") }
        var skip = offset, result = Data()
        result.reserveCapacity(count)
        for run in item.runs {
            if skip >= run.length { skip -= run.length; continue }
            let take = Int(min(run.length - skip, Int64(count - result.count)))
            if take > 0 { result.append(try readPhysical(offset: run.offset + skip, count: take)) }
            if result.count == count { return result }
            skip = 0
        }
        throw RecoveryError("候選資料缺少磁區。")
    }

    func verifySample(_ item: RecoveryCandidate) throws {
        let sample = try RecoveryCatalog.sampleHash(size: item.size) { try read(item, offset: $0, count: $1) }
        guard sample == item.sample else { throw RecoveryError("來源資料已變更，請重新掃描。") }
    }
}

private func catalogPOSIX(_ code: Int32 = errno) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }

private func preadChunk(_ fd: Int32, offset: Int64, count: Int) throws -> Data {
    var data = Data(count: count)
    try data.withUnsafeMutableBytes { raw in
        var done = 0
        while done < count {
            let n = Darwin.pread(fd, raw.baseAddress!.advanced(by: done), count - done, offset + Int64(done))
            if n > 0 { done += n }
            else if n == 0 { throw RecoveryError("來源在預期的資料結尾前停止回應。") }
            else if errno != EINTR { throw catalogPOSIX() }
        }
    }
    return data
}

private func hex(_ bytes: SHA256.Digest) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
