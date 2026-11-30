import Foundation
import Darwin

struct RecoveryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct RawDiskAccessDenied: LocalizedError {
    static let message = "macOS 未允許拾光恢復讀取這顆硬碟。"
    var errorDescription: String? { Self.message }

    static func matches(_ text: String) -> Bool {
        text.contains(message) || text.contains("macOS 的隱私權保護阻止了外接磁碟存取")
            || text.contains("無法以唯讀方式開啟來源：Operation not permitted")
    }
}

struct CommandResult {
    var status: Int32
    var data: Data
    var text: String { String(decoding: data, as: UTF8.self) }
}

enum Commands {
    static func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(status: process.terminationStatus, data: data)
    }

    static func plist(_ arguments: [String]) throws -> [String: Any] {
        let result = try run("/usr/sbin/diskutil", arguments)
        guard result.status == 0,
              let plist = try PropertyListSerialization.propertyList(from: result.data, format: nil) as? [String: Any]
        else { throw RecoveryError("無法讀取磁碟資料：\(result.text.prefix(300))") }
        return plist
    }
}

struct DiskVolume: Codable, Hashable {
    var device: String
    var name: String
    var mountPoint: String?
    var encrypted: Bool
    var filesystem: String
}

struct RecoveryDisk: Codable, Identifiable, Hashable {
    var device: String
    var mediaName: String
    var size: Int64
    var blockSize: Int
    var partitionUUIDs: [String]
    var volumes: [DiskVolume]
    var spansMultipleDisks: Bool

    var id: String { partitionUUIDs.isEmpty ? "\(mediaName):\(size)" : partitionUUIDs.sorted().joined(separator: ":") }
    var name: String { volumes.map(\.name).filter { !$0.isEmpty && $0 != "EFI" }.joined(separator: "、").nilIfEmpty ?? mediaName }
    var encrypted: Bool { volumes.contains(where: \.encrypted) }
    var isYellow: Bool { name.contains("黄色") || name.contains("黃色") }
    var rawPath: String { "/dev/r\(device)" }
    var filesystems: String { Array(Set(volumes.map(\.filesystem).filter { !$0.isEmpty })).sorted().joined(separator: " / ") }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

enum DiskInventory {
    static func info(_ deviceOrMount: String) throws -> [String: Any] {
        try Commands.plist(["info", "-plist", deviceOrMount])
    }

    static func externalDisks(details: (String, [String: Any]) throws -> [String: Any] = { device, _ in try info(device) }) throws -> [RecoveryDisk] {
        let list = try Commands.plist(["list", "-plist", "external", "physical"])
        // Fail closed: APFS topology is needed to identify sibling volumes safely.
        let apfs = try Commands.plist(["apfs", "list", "-plist"])
        let containers = apfs["Containers"] as? [[String: Any]] ?? []
        let entries = list["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        var disks: [RecoveryDisk] = []
        for entry in entries {
            guard let device = entry["DeviceIdentifier"] as? String else { continue }
            let diskInfo = try details(device, entry)
            guard diskInfo["Internal"] as? Bool == false,
                  diskInfo["WholeDisk"] as? Bool == true,
                  diskInfo["VirtualOrPhysical"] as? String == "Physical"
            else { continue }
            var volumes: [DiskVolume] = []
            var spans = false
            let partitions = entry["Partitions"] as? [[String: Any]] ?? []
            let partitionIDs = Set(partitions.compactMap { $0["DeviceIdentifier"] as? String })
            for partition in partitions {
                guard let pd = partition["DeviceIdentifier"] as? String,
                      partition["Content"] as? String != "EFI"
                else { continue }
                if partition["Content"] as? String != "Apple_APFS" {
                    let pi = try details(pd, partition)
                    volumes.append(volume(pi, fallbackDevice: pd))
                }
            }
            for container in containers {
                let stores = container["PhysicalStores"] as? [[String: Any]] ?? []
                let storeIDs = stores.compactMap { $0["DeviceIdentifier"] as? String }
                guard !partitionIDs.isDisjoint(with: storeIDs) else { continue }
                if stores.count != 1 { spans = true }
                for v in container["Volumes"] as? [[String: Any]] ?? [] {
                    guard let vd = v["DeviceIdentifier"] as? String else { continue }
                    let vi = try details(vd, v)
                    volumes.append(volume(vi, fallbackDevice: vd))
                }
            }
            // Whole-disk filesystems have no partition entries.
            if partitions.isEmpty, let fs = diskInfo["FilesystemType"] as? String, !fs.isEmpty {
                volumes.append(volume(diskInfo, fallbackDevice: device))
            }
            disks.append(RecoveryDisk(
                device: device,
                mediaName: diskInfo["MediaName"] as? String ?? diskInfo["IORegistryEntryName"] as? String ?? device,
                size: (diskInfo["TotalSize"] as? NSNumber)?.int64Value ?? (entry["Size"] as? NSNumber)?.int64Value ?? 0,
                blockSize: (diskInfo["DeviceBlockSize"] as? NSNumber)?.intValue ?? 512,
                partitionUUIDs: partitions.compactMap { $0["DiskUUID"] as? String },
                volumes: volumes, spansMultipleDisks: spans))
        }
        return disks.sorted { a, b in a.isYellow != b.isYellow ? a.isYellow : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    private static func volume(_ info: [String: Any], fallbackDevice: String) -> DiskVolume {
        DiskVolume(device: info["DeviceIdentifier"] as? String ?? fallbackDevice,
                   name: info["VolumeName"] as? String ?? fallbackDevice,
                   mountPoint: (info["MountPoint"] as? String)?.nilIfEmpty,
                   encrypted: (info["Encryption"] as? Bool == true) || (info["FileVault"] as? Bool == true) || (info["Locked"] as? Bool == true),
                   filesystem: info["FilesystemUserVisibleName"] as? String ?? info["FilesystemType"] as? String ?? "")
    }

    static func resolve(_ expected: RecoveryDisk) throws -> RecoveryDisk {
        let matches = try externalDisks().filter { $0.id == expected.id && $0.size == expected.size && $0.mediaName == expected.mediaName }
        guard matches.count == 1, let disk = matches.first else {
            throw RecoveryError("來源硬碟已拔除、身分有變或無法唯一識別。請重新整理後選擇硬碟。")
        }
        guard !disk.partitionUUIDs.isEmpty else { throw RecoveryError("這顆硬碟沒有可核對的分割區 UUID；為避免掃錯裝置，本版不直接掃描它。請改用其磁碟映像。") }
        guard !disk.encrypted else { throw RecoveryError("來源含有加密卷宗。本版的檔案特徵掃描無法還原加密資料，請先使用支援該加密格式的恢復工具。") }
        guard !disk.spansMultipleDisks else { throw RecoveryError("來源是跨磁碟容器，本版只支援單顆實體外接硬碟。") }
        return disk
    }

    static func volumeRoot(for path: URL) throws -> URL {
        let resolved = path.resolvingSymlinksInPath().standardizedFileURL
        let values = try resolved.resourceValues(forKeys: [.volumeURLKey])
        guard let root = values.volume else { throw RecoveryError("無法識別儲存位置所在的磁碟。") }
        return root
    }

    static func physicalDevices(for path: URL) throws -> Set<String> {
        let root = try volumeRoot(for: path)
        return try physicalDevices(volume: root.path)
    }

    // Independently identify the mounted output before unmounting a source.
    static func mountedPhysicalDevices(containing path: URL) throws -> Set<String> {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { throw RecoveryError("無法核對儲存卷宗。") }
        var best = "", device = ""
        for record in UnsafeBufferPointer(start: entries, count: Int(count)) {
            let mount = withUnsafeBytes(of: record.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            if (mount == "/" || path.path == mount || path.path.hasPrefix(mount + "/")), mount.count > best.count {
                best = mount
                device = withUnsafeBytes(of: record.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            }
        }
        guard device.hasPrefix("/dev/disk"), !(best == "/" && path.path.hasPrefix("/Volumes/")) else {
            throw RecoveryError("找不到儲存位置所在的已掛載磁碟。")
        }
        return try physicalDevices(volume: device)
    }

    private static func physicalDevices(volume: String) throws -> Set<String> {
        let vi = try info(volume)
        if let stores = vi["APFSPhysicalStores"] as? [[String: Any]], !stores.isEmpty {
            return try Set(stores.map { store in
                guard let id = store["APFSPhysicalStore"] as? String else { throw RecoveryError("無法識別 APFS 實體磁碟。") }
                let pi = try info(id)
                guard let parent = pi["ParentWholeDisk"] as? String else { throw RecoveryError("無法識別 APFS 實體磁碟。") }
                return parent
            })
        }
        guard let parent = vi["ParentWholeDisk"] as? String else { throw RecoveryError("無法識別儲存位置的實體磁碟；請選擇本機或直接連接的磁碟。") }
        return [parent]
    }

    static func ensureDifferentDisk(source: RecoveryDisk, destination: URL) throws {
        let devices = try physicalDevices(for: destination)
        guard !devices.contains(source.device) else {
            throw RecoveryError("儲存位置與來源在同一顆實體硬碟，會覆寫待恢復的資料。請選擇另一顆硬碟。")
        }
    }

    static func availableBytes(at url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        guard let bytes = attrs[.systemFreeSize] as? NSNumber else { throw RecoveryError("無法取得儲存位置的剩餘空間。") }
        return bytes.int64Value
    }

    static func validateDestination(_ destination: URL, source: RecoverySource,
                                    requiredBytes: Int64 = 1_073_741_824, largestFileBytes: Int64? = nil) throws {
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: destination.path, isDirectory: &directory), directory.boolValue else {
            throw RecoveryError("請選擇已存在、可寫入的儲存資料夾。")
        }
        guard fm.isWritableFile(atPath: destination.path) else { throw RecoveryError("無法寫入儲存資料夾。") }
        if let disk = source.disk { try ensureDifferentDisk(source: disk, destination: destination) }
        let root = try volumeRoot(for: destination)
        let vi = try info(root.path)
        let fs = (vi["FilesystemType"] as? String ?? "").lowercased()
        guard fs != "msdos" || (largestFileBytes.map { $0 <= Int64(UInt32.max) } ?? false) else {
            throw RecoveryError("FAT32 無法儲存超過 4GB 的影片。請選擇 APFS、HFS+ 或 exFAT 磁碟。")
        }
        guard try availableBytes(at: destination) >= requiredBytes else {
            throw RecoveryError("儲存位置空間不足，需要至少 \(formattedBytes(requiredBytes))。")
        }
    }
}

struct RecoverySource: Codable, Hashable {
    var disk: RecoveryDisk?
    var imagePath: String?
    var imageSize: Int64?
    var imageResourceID: UInt64?
    var name: String { disk?.name ?? URL(fileURLWithPath: imagePath ?? "").lastPathComponent }
    var size: Int64 { disk?.size ?? imageSize ?? 0 }
    var isDevice: Bool { disk != nil }

    func matches(_ other: RecoverySource) -> Bool {
        if let disk, let target = other.disk {
            return disk.id == target.id && disk.size == target.size && disk.mediaName == target.mediaName
        }
        guard let imagePath, let path = other.imagePath else { return false }
        return imagePath == path && imageResourceID == other.imageResourceID && imageSize == other.imageSize
    }

    static func image(_ url: URL) throws -> RecoverySource {
        let real = url.resolvingSymlinksInPath().standardizedFileURL
        let values = try real.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size >= 512 else {
            throw RecoveryError("請選擇至少 512 bytes 的原始磁碟映像檔（.dd、.img 或未壓縮 .dmg）。")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: real.path)
        return RecoverySource(imagePath: real.path, imageSize: Int64(size), imageResourceID: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    func checkedImageURL() throws -> URL {
        guard let imagePath else { throw RecoveryError("未選擇來源。") }
        let fresh = try RecoverySource.image(URL(fileURLWithPath: imagePath))
        guard fresh.imageSize == imageSize, fresh.imageResourceID == imageResourceID else {
            throw RecoveryError("映像檔已被替換或大小有變，不能延續這個掃描。")
        }
        // Compressed/encrypted Apple disk images are containers, not raw sectors.
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: imagePath))
        defer { try? handle.close() }
        if let end = try? handle.seekToEnd(), end >= 512 {
            try handle.seek(toOffset: end - 512)
            let trailer = try handle.read(upToCount: 512) ?? Data()
            if trailer.prefix(4) == Data("koly".utf8) {
                throw RecoveryError("這是封裝的 Apple DMG，不能直接當成原始磁區掃描。請先轉換為 .dd／.img 原始映像，或直接掃描實體外接硬碟。")
            }
        }
        return URL(fileURLWithPath: imagePath)
    }
}

struct RecoveryConfig: Codable {
    var version: Int = 1
    var id: String
    var createdAt: Date
    var ownerUID: UInt32
    var source: RecoverySource
    var jobPath: String
    var photos: Bool
    var videos: Bool
    var keepBroken: Bool
    var catalogOnly: Bool? = nil

    var isCatalog: Bool { catalogOnly == true }
    var jobURL: URL { URL(fileURLWithPath: jobPath, isDirectory: true) }
    var configURL: URL { jobURL.appendingPathComponent("工作設定.json") }
    var stateURL: URL { jobURL.appendingPathComponent("掃描狀態.json") }
    var canResume: Bool { FileManager.default.fileExists(atPath: jobURL.appendingPathComponent("photorec.ses").path) }

    var engineCommand: String {
        // HEIC and MP4 share the MOV file family in PhotoRec 7.2.
        var types = [String]()
        if photos { types += ["jpg", "png", "gif", "tif", "bmp", "crw", "raf", "orf", "rw2", "mrw", "x3f"] }
        if photos || videos { types += ["mov"] }
        if videos { types += ["riff", "mpg", "mkv", "flv", "m2ts", "ts", "asf", "dv", "rm"] }
        let options = keepBroken ? "keep_corrupted_file" : "keep_corrupted_file_no"
        let blockSize = max(512, source.disk?.blockSize ?? 512)
        return "partition_none,blocksize,\(blockSize),options,\(options),fileopt,everything,disable," + types.map { "\($0),enable" }.joined(separator: ",") + ",wholespace,search"
    }
}

/// Held across unmount, carving and read-only remount. Multiple writers can
/// share a destination, but no scan may unmount another job's storage.
final class ScanStorage {
    struct Plan {
        var modes: [String: Int32]
        var output: Set<String>
    }
    private var descriptors: [Int32] = []

    static func plan(source: RecoverySource, destination: URL, comparing: Bool = false) throws -> Plan {
        let output = try DiskInventory.physicalDevices(for: destination)
        var modes = Dictionary(uniqueKeysWithValues: output.map { ("store-" + $0, LOCK_SH) })
        if let disk = source.disk {
            guard !output.contains(disk.device) else { throw RecoveryError("請把恢復結果儲存到另一顆實體磁碟。") }
            modes["store-" + disk.device] = comparing ? LOCK_SH : LOCK_EX
        } else {
            let url = try source.checkedImageURL()
            for device in try DiskInventory.physicalDevices(for: url) { modes["store-" + device] = LOCK_SH }
            var info = stat()
            guard stat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            modes["image-\(UInt32(bitPattern: info.st_dev))-\(info.st_ino)"] = LOCK_EX
        }
        return Plan(modes: modes, output: output)
    }

    static func directory(owner: UInt32) throws -> URL {
        try JobFiles.supportURL(ownerUID: owner).appendingPathComponent("Locks", isDirectory: true)
    }

    static func outputLease(for destination: URL, owner: UInt32) throws -> ScanStorage {
        let disks = try DiskInventory.physicalDevices(for: destination)
        let plan = Plan(modes: Dictionary(uniqueKeysWithValues: disks.map { ("store-" + $0, LOCK_SH) }), output: disks)
        try prepare(plan, owner: owner)
        return try ScanStorage(plan, owner: owner)
    }

    static func prepare(_ plan: Plan, owner: UInt32) throws {
        let root = try directory(owner: owner)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in plan.modes.keys {
            let fd = open(root.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_CREAT | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw RecoveryError("無法建立磁碟工作鎖。") }
            close(fd)
        }
    }

    init(_ plan: Plan, owner: UInt32) throws {
        let root = try Self.directory(owner: owner)
        do {
            for (name, mode) in plan.modes.sorted(by: { $0.key < $1.key }) {
                let fd = open(root.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard fd >= 0 else { throw RecoveryError("無法取得磁碟工作鎖。") }
                descriptors.append(fd)
                var info = stat()
                guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == owner,
                      flock(fd, mode | LOCK_NB) == 0 else {
                    throw RecoveryError("另一項工作正在使用這個來源或儲存磁碟。可以選另一顆磁碟，或先暫停相關工作。")
                }
            }
        } catch { release(); throw error }
    }

    private func release() {
        descriptors.forEach { close($0) }
        descriptors.removeAll()
    }
    deinit { release() }
}

enum JobPhase: String, Codable {
    case preparing, authorizing, scanning, pausing, paused, completed, failed, interrupted
    var active: Bool { [.preparing, .authorizing, .scanning, .pausing].contains(self) }
    var title: String {
        switch self {
        case .preparing: return "正在核對磁碟"
        case .authorizing: return "等待系統授權"
        case .scanning: return "正在搜尋相片與影片"
        case .pausing: return "正在儲存掃描進度"
        case .paused: return "掃描已暫停"
        case .completed: return "掃描已完成"
        case .failed: return "掃描已停止"
        case .interrupted: return "掃描中斷，可嘗試繼續"
        }
    }
}

struct RecoveryState: Codable, Equatable {
    var phase: JobPhase
    var message: String
    var updatedAt: Date = Date()
    var pid: Int32 = 0
    var enginePID: Int32 = 0
    var pass: Int = 0
    var offset: Int64 = 0
    var total: Int64 = 0
    var found: Int = 0
    var elapsed: Double = 0
    var bytesPerSecond: Double = 0
    var readErrors: Int = 0
    var remountMessage: String = ""
    var fraction: Double { total > 0 ? min(1, max(0, Double(offset) / Double(total))) : 0 }
    func scanSpeedLabel(at now: Date = Date()) -> String {
        guard phase == .scanning, now.timeIntervalSince(updatedAt) <= 5,
              bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return "— MB/s" }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
    }
}

// Scan-position throughput, averaged over recent progress reports. Monotonic
// time avoids clock adjustments; resume/pass changes always get a new baseline.
struct ScanSpeedMeter {
    private var samples: [(time: Double, offset: Int64)] = []
    private var pass = 0
    private var lastAdvance = 0.0
    mutating func reset(offset: Int64, pass: Int, at time: Double) {
        samples = [(time, offset)]; self.pass = pass; lastAdvance = time
    }
    mutating func record(offset: Int64, pass: Int, at time: Double) -> Double {
        guard let last = samples.last, time > last.time, offset >= last.offset, pass == self.pass else {
            reset(offset: offset, pass: pass, at: time); return 0
        }
        if offset > last.offset { lastAdvance = time }
        samples.append((time, offset))
        return value(at: time)
    }
    mutating func value(at time: Double) -> Double {
        while samples.count > 2 && samples[1].time <= time - 5 { samples.removeFirst() }
        guard let first = samples.first, let last = samples.last,
              time >= last.time, time - lastAdvance < 5, time > first.time else { return 0 }
        let rate = Double(last.offset - first.offset) / (time - first.time)
        return rate.isFinite ? max(0, rate) : 0
    }
}

enum JobFiles {
    static let scanRecordsFolder = "拾光掃描紀錄"
    static func supportURL(ownerUID: UInt32) throws -> URL {
        guard let account = getpwuid(uid_t(ownerUID)) else { throw RecoveryError("找不到使用者帳戶。") }
        return URL(fileURLWithPath: String(cString: account.pointee.pw_dir), isDirectory: true)
            .appendingPathComponent("Library/Application Support/ShiguangRecovery", isDirectory: true)
    }

    static func lockURL(_ config: RecoveryConfig) throws -> URL {
        try supportURL(ownerUID: config.ownerUID).appendingPathComponent("Locks/\(config.id).lock")
    }

    static func prepareLock(_ config: RecoveryConfig) throws {
        let lock = try lockURL(config)
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecoveryError("無法建立本機工作鎖。") }
        close(fd)
    }

    static func isRunning(_ job: URL) -> Bool {
        guard let config = try? read(RecoveryConfig.self, from: job.appendingPathComponent("工作設定.json")),
              let lock = try? lockURL(config) else { return false }
        let fd = open(lock.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
        return errno == EWOULDBLOCK
    }
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder.encode(value).write(to: url, options: .atomic)
    }
    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try decoder.decode(type, from: Data(contentsOf: url))
    }

    private static func whileIdle<T>(_ config: RecoveryConfig, _ body: () throws -> T) throws -> T? {
        let fd = open(try lockURL(config).path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return try body()
    }

    private struct LoggedProgress: Decodable {
        let event: String
        let pass: Int
        let offset, total: Int64
        let found: Int
        let elapsed: Double
    }

    static func scanState(_ config: RecoveryConfig, repairLegacy: Bool = false) throws -> RecoveryState {
        let saved = try read(RecoveryState.self, from: config.stateURL)
        // Older builds replaced progress with zero when a resume failed before
        // PhotoRec started. Its checkpoint and previous progress events survived.
        guard saved.phase == .failed, saved.offset == 0, saved.found == 0,
              saved.pid == 0 || RawDiskAccessDenied.matches(saved.message), config.canResume,
              let log = try? FileHandle(forReadingFrom: config.jobURL.appendingPathComponent("引擎輸出.log"))
        else { return saved }
        defer { try? log.close() }
        guard let end = try? log.seekToEnd() else { return saved }
        guard (try? log.seek(toOffset: end > 65536 ? end - 65536 : 0)) != nil,
              let tail = try? log.read(upToCount: 65536) else { return saved }
        for line in tail.split(separator: 10).reversed() {
            guard let event = try? decoder.decode(LoggedProgress.self, from: line),
                  event.event == "progress", event.total > 0, event.total == config.source.size,
                  (0...event.total).contains(event.offset), event.pass >= 0, event.found >= 0,
                  event.elapsed.isFinite, event.elapsed >= 0 else { continue }
            var restored = saved
            restored.phase = .paused
            restored.pid = 0; restored.enginePID = 0; restored.bytesPerSecond = 0
            restored.pass = event.pass; restored.offset = event.offset; restored.total = event.total
            restored.found = event.found; restored.elapsed = event.elapsed
            if RawDiskAccessDenied.matches(saved.message) { restored.message = RawDiskAccessDenied.message }
            if repairLegacy, let lease = try? ScanStorage.outputLease(for: config.jobURL, owner: config.ownerUID) {
                defer { withExtendedLifetime(lease) {} }
                if let current = try? whileIdle(config, {
                    let latest = try read(RecoveryState.self, from: config.stateURL)
                    guard latest == saved, config.canResume else { return latest }
                    try write(restored, to: config.stateURL)
                    return restored
                }) { return current }
            }
            return restored
        }
        return saved
    }

    // The caller holds an output lease. A late authorization dialog must not
    // overwrite a newer attempt or a worker that has already started.
    static func recordLaunchFailure(_ config: RecoveryConfig, previous: RecoveryState?, message: String) throws -> RecoveryState? {
        try whileIdle(config) {
            let current = try? read(RecoveryState.self, from: config.stateURL)
            guard current == previous, current?.phase != .completed else { return current }
            var state = (try? scanState(config)) ?? current ?? RecoveryState(phase: .failed, message: "", total: config.source.size)
            state.phase = config.canResume ? .paused : .failed
            state.message = message; state.updatedAt = Date()
            state.pid = 0; state.enginePID = 0; state.bytesPerSecond = 0
            try write(state, to: config.stateURL)
            return state
        } ?? nil
    }
    static func prepare(source: RecoverySource, destination: URL, photos: Bool, videos: Bool, keepBroken: Bool,
                        catalog: Bool = false) throws -> RecoveryConfig {
        guard photos || videos else { throw RecoveryError("請至少選擇相片或影片。") }
        var checked = source
        if let disk = source.disk { checked.disk = try DiskInventory.resolve(disk) }
        else { _ = try source.checkedImageURL() }
        let real = destination.resolvingSymlinksInPath().standardizedFileURL
        try DiskInventory.validateDestination(real, source: checked)
        let plan = try ScanStorage.plan(source: checked, destination: real)
        try ScanStorage.prepare(plan, owner: getuid())
        let lease = try ScanStorage(plan, owner: getuid())
        defer { withExtendedLifetime(lease) {} }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let id = UUID().uuidString
        let parent = real.appendingPathComponent(catalog ? scanRecordsFolder : "拾光恢復結果", isDirectory: true)
        if FileManager.default.fileExists(atPath: parent.path) {
            guard parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.standardizedFileURL.path else { throw RecoveryError("結果資料夾是符號連結，請選擇其他儲存位置。") }
        }
        let job = parent.appendingPathComponent("\(formatter.string(from: Date()))_\(id.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let config = RecoveryConfig(id: id, createdAt: Date(), ownerUID: getuid(), source: checked, jobPath: job.path,
                                    photos: photos, videos: videos, keepBroken: keepBroken, catalogOnly: catalog ? true : nil)
        try write(config, to: config.configURL)
        try prepareLock(config)
        try write(RecoveryState(phase: .preparing, message: "準備掃描；來源只會以唯讀方式開啟。", total: checked.size), to: config.stateURL)
        return config
    }

    static func validateForWorker(_ config: RecoveryConfig, configURL: URL) throws {
        guard config.version == 1, UUID(uuidString: config.id) != nil, config.ownerUID > 0,
              config.photos || config.videos, (config.source.disk != nil) != (config.source.imagePath != nil)
        else { throw RecoveryError("工作設定不完整。") }
        let job = config.jobURL
        let bootstrap = try supportURL(ownerUID: config.ownerUID).appendingPathComponent("Launch/\(config.id).json")
        guard configURL.standardizedFileURL.path == config.configURL.path || configURL.standardizedFileURL.path == bootstrap.path else { throw RecoveryError("工作設定路徑不符。") }
        var st = stat()
        guard lstat(configURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == config.ownerUID else { throw RecoveryError("工作設定的擁有者或權限不符。") }
        // Older jobs may still have an internal bootstrap. Check the canonical
        // output as the job owner before starting any work.
        if geteuid() != 0 {
            guard job.path == job.resolvingSymlinksInPath().standardizedFileURL.path,
                  lstat(job.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == config.ownerUID,
                  (st.st_mode & 0o022) == 0 else { throw RecoveryError("工作資料夾的擁有者或權限不符。") }
        }
        guard getuid() == 0 || getuid() == config.ownerUID else { throw RecoveryError("工作不是由目前使用者建立。") }
    }
}

enum MediaKind: String, CaseIterable, Codable { case all = "全部", photo = "相片", video = "影片", fragment = "片段" }
struct RecoveredMedia: Identifiable, Hashable, Codable {
    var url: URL
    var size: Int64
    var modified: Date
    var kind: MediaKind
    var isThumbnail: Bool
    var isBroken: Bool
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isVideoFile: Bool { kind == .video || (kind == .fragment && MediaIndex.videoExtensions.contains(url.pathExtension.lowercased())) }

    func matchesFile(_ info: stat) -> Bool {
        let timestamp = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_size == size &&
            abs(timestamp - modified.timeIntervalSince1970) < 0.002
    }

    var isCurrentFile: Bool {
        var info = stat()
        return url.isFileURL && lstat(url.path, &info) == 0 && matchesFile(info)
    }
}

struct MediaIndex: Equatable {
    var items: [RecoveredMedia]
    var bytes: Int64
    var photos: Int { items.filter { $0.kind == .photo }.count }
    var videos: Int { items.filter { $0.kind == .video }.count }

    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "jp2", "cr2", "cr3", "crw", "nef", "arw", "dng", "orf", "rw2", "raf", "mrw", "x3f", "pef", "sr2"]
    static let videoDemuxers: [String: String] = {
        let families = [
            ("avi", "avi divx"), ("flv", "flv"), ("asf", "asf wmv"), ("dv", "dv dif"),
            ("rm", "rm rmvb"), ("matroska,webm", "mkv webm"),
            ("mov,mp4,m4a,3gp,3g2,mj2", "mov qt mp4 m4v 3gp 3gpp 3g2 3gpp2 f4v"),
            ("mpeg,mpegvideo,m4v", "mpg mpeg mpe m1v m2v m2p vob dat mod"),
            ("mpegts", "m2ts mts mt2s ts m2t tod")
        ]
        var result: [String: String] = [:]
        for (demuxers, extensions) in families {
            for ext in extensions.split(separator: " ") { result[String(ext)] = demuxers }
        }
        return result
    }()
    static let videoExtensions = Set(videoDemuxers.keys)

    // DAT is also used for ordinary application data. Check the VCD wrapper or MPEG pack.
    static func isVCD(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var header = [UInt8](repeating: 0, count: 24), info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Darwin.read(fd, &header, 24) == 24 else { return false }
        return (header[0..<4].elementsEqual("RIFF".utf8) && header[8..<12].elementsEqual("CDXA".utf8)) ||
            (header[0..<4].elementsEqual([0,0,1,0xba]) && (header[4] >> 4 == 2 || header[4] >> 6 == 1))
    }

    // .ts is also used for TypeScript and translation catalogues. Require
    // consecutive MPEG transport packet headers when browsing a live volume.
    static func isTransportStream(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let capacity = 1224
        var bytes = [UInt8](repeating: 0, count: capacity), info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        let count = Darwin.read(fd, &bytes, capacity)
        for packetSize in [188, 192, 204] where count > 3 * packetSize + 3 {
            let starts = min(packetSize, count - 3 * packetSize - 3)
            if (0..<starts).contains(where: { start in
                (0..<4).allSatisfy { packet in
                    let index = start + packet * packetSize
                    return bytes[index] == 0x47 && bytes[index + 3] & 0x30 != 0
                }
            }) { return true }
        }
        return false
    }

    private static let mediaKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    static func recoveredFile(at url: URL) -> RecoveredMedia? {
        guard let values = try? url.resourceValues(forKeys: mediaKeys), values.isRegularFile == true,
              values.isSymbolicLink != true, let size = values.fileSize, size > 0 else { return nil }
        let ext = url.pathExtension.lowercased(), name = url.lastPathComponent
        let kind: MediaKind
        if name.contains("_mdat") || name.contains("_ftyp") { kind = .fragment }
        else if photoExtensions.contains(ext) { kind = .photo }
        else if videoExtensions.contains(ext), ext != "dat" || isVCD(url) { kind = .video }
        else { return nil }
        return RecoveredMedia(url: url, size: Int64(size), modified: values.contentModificationDate ?? .distantPast,
                              kind: kind, isThumbnail: name.hasPrefix("t"), isBroken: name.hasPrefix("b") || kind == .fragment)
    }

    static func read(_ job: URL) -> MediaIndex {
        let fm = FileManager.default
        let keys = Array(mediaKeys)
        var items: [RecoveredMedia] = []
        let children = (try? fm.contentsOfDirectory(at: job, includingPropertiesForKeys: nil)) ?? []
        for dir in children where dir.lastPathComponent.hasPrefix("recup_dir.") {
            guard let dv = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), dv.isDirectory == true, dv.isSymbolicLink != true,
                  let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if let item = recoveredFile(at: url) { items.append(item) }
            }
        }
        items.sort { a, b in a.modified != b.modified ? a.modified > b.modified : a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return MediaIndex(items: items, bytes: items.reduce(0) { $0 + $1.size })
    }
}

func formattedBytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
func formattedDuration(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "估算中" }
    let value = Int(seconds)
    if value >= 3600 { return "\(value / 3600) 小時 \(value % 3600 / 60) 分" }
    if value >= 60 { return "\(value / 60) 分 \(value % 60) 秒" }
    return "\(value) 秒"
}

