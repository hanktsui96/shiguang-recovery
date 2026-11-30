// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

enum DuplicateError: String, LocalizedError {
    case changed = "dupe_changed"
    case unsafePath = "dupe_unsafe"
    case occupied = "dupe_occupied"
    case busy = "dupe_busy"
    case noKeeper = "dupe_no_keeper"
    case review = "dupe_review_first"
    case unreadable = "dupe_unreadable"
    var errorDescription: String? { rawValue }
}

struct DuplicateStamp: Equatable {
    let device: dev_t, inode: ino_t, bytes: off_t, seconds: Int, nanos: Int
    init(_ s: stat) {
        device = s.st_dev
        inode = s.st_ino
        bytes = s.st_size
        seconds = s.st_mtimespec.tv_sec
        nanos = s.st_mtimespec.tv_nsec
    }
}

private final class DuplicateDescriptor {
    let fd: Int32
    init(_ fd: Int32) throws {
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        self.fd = fd
    }
    deinit { close(fd) }
    func info() throws -> stat {
        var s = stat()
        guard fstat(fd, &s) == 0 else { throw DuplicateError.changed }
        return s
    }
}

struct DuplicateFile: Identifiable {
    let media: RecoveredMedia, relative: String, stamp: DuplicateStamp, digest: SHA256.Digest
    var id: String { relative }
    var width = 0, height = 0, verified = false
    var pixels: Int64 { Int64(width) * Int64(height) }
}

/// Staged paths mirror the original hierarchy. Each exclusive rename is the entire durable transaction for one file.
final class DuplicateStore {
    static let shelf = ".shiguang-duplicates"
    let job: RecoveryConfig
    private let root: DuplicateDescriptor
    private let device: dev_t
    private let rootNames: [String]
    private let protectedImage: DuplicateStamp?
    init(_ job: RecoveryConfig) throws {
        guard job.ownerUID == getuid(), job.version == 1, UUID(uuidString: job.id) != nil,
            (job.source.disk != nil) != (job.source.imagePath != nil)
        else { throw DuplicateError.unsafePath }
        guard let physical = realpath(job.jobPath, nil) else { throw DuplicateError.unsafePath }
        let path = String(cString: physical)
        free(physical)
        let names = [path, URL(fileURLWithPath: path).standardizedFileURL.path]
        guard names.contains(job.jobURL.path) else { throw DuplicateError.unsafePath }
        self.rootNames = names
        let root = try DuplicateDescriptor(open(job.jobPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
        let info = try root.info()
        guard info.st_uid == getuid() else { throw DuplicateError.unsafePath }
        self.job = job
        self.root = root
        self.device = info.st_dev
        var sourceInfo = stat()
        if let path = job.source.imagePath, stat(path, &sourceInfo) == 0 {
            protectedImage = DuplicateStamp(sourceInfo)
        } else {
            protectedImage = nil
        }
    }
    private func parts(_ relative: String) throws -> [String] {
        let components = relative.components(separatedBy: "/")
        guard components.count >= 2, let first = components.first, first.hasPrefix("recup_dir."),
            let number = Int(first.dropFirst(10)), number > 0,
            !components.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0.contains("\0") })
        else { throw DuplicateError.unsafePath }
        return components
    }
    func relative(_ media: RecoveredMedia) throws -> String {
        guard let prefix = rootNames.map({ $0 + "/" }).first(where: media.url.path.hasPrefix) else {
            throw DuplicateError.unsafePath
        }
        let rel = String(media.url.path.dropFirst(prefix.count))
        _ = try parts(rel)
        return rel
    }
    private func directory(_ components: [String], create: Bool = false) throws -> DuplicateDescriptor {
        var dir = root
        for name in components {
            if create, mkdirat(dir.fd, name, 0o700) != 0 && errno != EEXIST { throw DuplicateError.unsafePath }
            dir = try DuplicateDescriptor(openat(dir.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
            guard try dir.info().st_dev == device else { throw DuplicateError.unsafePath }
        }
        return dir
    }
    private func checkRegular(_ s: stat, at relative: String) throws {
        guard s.st_mode & S_IFMT == S_IFREG, s.st_dev == device,
            !(protectedImage == nil && job.source.imageResourceID == s.st_ino),
            !(s.st_dev == protectedImage?.device && s.st_ino == protectedImage?.inode),
            job.source.imagePath != job.jobPath + "/" + relative
        else { throw DuplicateError.unsafePath }
    }
    func snapshot(_ media: RecoveredMedia) throws -> DuplicateFile {
        let rel = try relative(media)
        let components = try parts(rel)
        let parent = try directory(Array(components.dropLast()))
        let file = try DuplicateDescriptor(
            openat(parent.fd, components.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC))
        let s = try file.info()
        try checkRegular(s, at: rel)
        guard media.matchesFile(s) else { throw DuplicateError.changed }
        let handle = FileHandle(fileDescriptor: file.fd, closeOnDealloc: false)
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty else { break }
            hash.update(data: data)
        }
        let stamp = DuplicateStamp(s)
        guard try DuplicateStamp(file.info()) == stamp else { throw DuplicateError.changed }
        return DuplicateFile(media: media, relative: rel, stamp: stamp, digest: hash.finalize())
    }
    private func validateDestination() throws {
        let saved = try JobFiles.read(RecoveryConfig.self, from: job.configURL)
        guard saved.id == job.id, saved.jobPath == job.jobPath, saved.source == job.source,
            saved.ownerUID == getuid()
        else { throw DuplicateError.unsafePath }
        var check = stat()
        guard lstat(job.jobPath, &check) == 0, check.st_dev == device, try root.info().st_ino == check.st_ino else {
            throw DuplicateError.changed
        }
        if let disk = job.source.disk {
            let volumes = try DiskInventory.physicalDevices(for: job.jobURL)
            let mounted = try DiskInventory.mountedPhysicalDevices(containing: job.jobURL)
            try Self.checkOutput(source: disk, volumes: volumes, mounted: mounted, external: DiskInventory.externalDisks())
        }
    }
    static func checkOutput(source: RecoveryDisk, volumes: Set<String>, mounted: Set<String>, external: [RecoveryDisk])
        throws
    {
        guard volumes == mounted, !volumes.isEmpty, !source.partitionUUIDs.isEmpty else { throw DuplicateError.unsafePath }
        let recorded = Set(source.partitionUUIDs.map { $0.lowercased() })
        let outputs = external.filter { volumes.contains($0.device) }
        for output in outputs {
            let ids = Set(output.partitionUUIDs.map { $0.lowercased() })
            guard !ids.isEmpty, recorded.isDisjoint(with: ids) else { throw DuplicateError.unsafePath }
        }
        if volumes.contains(source.device), !outputs.contains(where: { $0.device == source.device }) {
            throw DuplicateError.unsafePath
        }
    }
    private func withWriteLock<T>(_ action: () throws -> T) throws -> T {
        try validateDestination()
        guard flock(root.fd, LOCK_EX | LOCK_NB) == 0 else { throw DuplicateError.busy }
        defer { flock(root.fd, LOCK_UN) }
        try JobFiles.prepareLock(job)
        let worker = try DuplicateDescriptor(open(try JobFiles.lockURL(job).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC))
        let comparison = try DuplicateDescriptor(
            openat(root.fd, "現有檔案比對.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600))
        guard flock(worker.fd, LOCK_SH | LOCK_NB) == 0, flock(comparison.fd, LOCK_SH | LOCK_NB) == 0 else {
            throw DuplicateError.busy
        }
        return try withExtendedLifetime((worker, comparison)) { try action() }
    }
    private func relocate(_ rel: String, restoring: Bool, expected: DuplicateStamp?) throws {
        let path = try parts(rel)
        let name = path.last!
        let parent = Array(path.dropLast())
        let from = try directory((restoring ? [Self.shelf] : []) + parent)
        let to = try directory((restoring ? [] : [Self.shelf]) + parent, create: true)
        var s = stat()
        guard fstatat(from.fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw DuplicateError.changed }
        try checkRegular(s, at: rel)
        guard expected == nil || DuplicateStamp(s) == expected else { throw DuplicateError.changed }
        guard renameatx_np(from.fd, name, to.fd, name, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY { throw DuplicateError.occupied }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    func stage(_ group: DuplicateGroup, keep: String, move: Set<String>, reviewed: Bool) throws {
        guard group.kind == .exact || reviewed else { throw DuplicateError.review }
        guard let keeper = group.files.first(where: { $0.id == keep }), keeper.verified,
            !move.isEmpty, !move.contains(keep), move.isSubset(of: Set(group.files.map(\.id)))
        else { throw DuplicateError.noKeeper }
        let selected = group.files.filter { move.contains($0.id) }
        guard group.kind != .exact || selected.allSatisfy({ $0.digest == keeper.digest }) else {
            throw DuplicateError.changed
        }
        try withWriteLock {
            for f in [keeper] + selected {
                let current = try snapshot(f.media)
                guard current.stamp == f.stamp, current.digest == f.digest else { throw DuplicateError.changed }
            }
            for f in selected {
                try Task.checkCancellation()
                let path = try parts(keeper.relative)
                let folder = try directory(Array(path.dropLast()))
                var status = stat()
                guard fstatat(folder.fd, path.last!, &status, AT_SYMLINK_NOFOLLOW) == 0,
                    DuplicateStamp(status) == keeper.stamp
                else { throw DuplicateError.changed }
                try relocate(f.relative, restoring: false, expected: f.stamp)
            }
        }
    }
    func staged() throws -> [String] {
        let url = job.jobURL.appendingPathComponent(Self.shelf)
        var st = stat()
        if fstatat(root.fd, Self.shelf, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return [] }
            throw DuplicateError.unsafePath
        }
        _ = try directory([Self.shelf])
        guard
            let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { throw DuplicateError.unsafePath }
        var result = [String]()
        for case let file as URL in walk {
            guard lstat(file.path, &st) == 0, st.st_dev == device, st.st_mode & S_IFMT != S_IFLNK else {
                walk.skipDescendants()
                continue
            }
            guard let prefix = rootNames.map({ $0 + "/" + Self.shelf + "/" }).first(where: file.path.hasPrefix) else {
                continue
            }
            let rel = String(file.path.dropFirst(prefix.count))
            if st.st_mode & S_IFMT == S_IFREG, (try? parts(rel)) != nil { result.append(rel) }
        }
        return result.sorted()
    }
    func restore(_ selection: Set<String>) throws {
        guard !selection.isEmpty else { return }
        try withWriteLock {
            for rel in selection.sorted() { try relocate(rel, restoring: true, expected: nil) }
        }
    }
}
