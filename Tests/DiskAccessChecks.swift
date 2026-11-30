import Foundation
import Darwin

@main enum DiskAccessChecks {
    static func attach(_ image: URL) throws -> DiskAttachment {
        let result = try Commands.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nomount", "-plist",
                                      "-imagekey", "diskimage-class=CRawDiskImage", image.path])
        guard result.status == 0,
              let description = try PropertyListSerialization.propertyList(from: result.data, format: nil) as? [String: Any],
              let entities = description["system-entities"] as? [[String: Any]],
              let path = entities.first?["dev-entry"] as? String else { throw RecoveryError("Could not attach test image") }
        let info = try DiskInventory.info(path)
        guard info["VirtualOrPhysical"] as? String == "Virtual", info["WholeDisk"] as? Bool == true,
              let size = info["TotalSize"] as? NSNumber, let block = info["DeviceBlockSize"] as? NSNumber,
              size.int64Value == (try image.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)) else {
            throw RecoveryError("Expected the newly created read-only virtual disk")
        }
        return try DiskAttachment(RecoveryDisk(device: URL(fileURLWithPath: path).lastPathComponent, mediaName: "Fixture",
            size: size.int64Value, blockSize: block.intValue, partitionUUIDs: ["Synthetic summer disk"], volumes: [], spansMultipleDisks: false))
    }

    static func detach(_ disk: DiskAttachment) throws {
        try disk.check()
        let result = try Commands.run("/usr/bin/hdiutil", ["detach", "/dev/" + disk.device])
        guard result.status == 0 else { throw RecoveryError(result.text) }
    }

    static func carve(_ source: FileHandle, engine: URL, into output: URL, existing: Set<Data>, expected: Data) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let child = Process()
        child.executableURL = engine
        child.currentDirectoryURL = output
        child.arguments = ["/d", "recup_dir", "/cmd", "/dev/fd/0", "partition_none,blocksize,512,fileopt,everything,disable,jpg,enable,wholespace,search"]
        child.environment = ["SHIGUANG_UID": String(getuid()), "SHIGUANG_GID": String(getgid()), "LC_ALL": "C"]
        child.standardInput = source; child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        try child.run(); child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw RecoveryError("Actual engine failed to scan virtual disk") }
        let photos = MediaIndex.read(output).items
        let recovered = try photos.filter { $0.kind == .photo && !$0.isThumbnail && !$0.isBroken }.map { try Data(contentsOf: $0.url) }
        precondition(existing.isSubset(of: Set(recovered)))
        precondition(recovered.filter { !existing.contains($0) } == [expected], "Recover the exact deleted JPEG alongside the two live files")
    }

    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--release-stdin" {
            try DiskAccessChannel.releaseStandardInput()
            var byte: UInt8 = 0
            guard Darwin.read(STDIN_FILENO, &byte, 1) == 0 else { throw RecoveryError("Detached stdin must be open at EOF") }
            return
        }
        // The worker inherits a real socket at fd 0. Verify that releasing it
        // yields EOF locally and closes the original channel to the parent.
        let channel = try DiskAccessChannel()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--release-stdin"]
        process.standardInput = channel.child
        try process.run()
        try channel.child.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0, try channel.parent.read(upToCount: 1)?.isEmpty != false else {
            throw RecoveryError("Failed to release the worker's authorization channel")
        }
        print("PASS: inherited authorization socket replaced with open, EOF-only stdin")

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("Shiguang session " + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let assets = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let expected = try Data(contentsOf: assets.appendingPathComponent("height.jpg"))
        let existing = try Set(["soda.jpg", "lane.jpg"].map { try Data(contentsOf: assets.appendingPathComponent($0)) })
        let image = tmp.appendingPathComponent("test.img")
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[3]), to: image)
        let before = try Data(contentsOf: image)
        let root = 19 * 512
        precondition(before.count == 1_474_560 && before[root + 64] == 0xe5)
        precondition(String(decoding: before[(root + 32)..<(root + 43)], as: UTF8.self) == "IMG_0016JPG")
        precondition(String(decoding: before[(root + 96)..<(root + 107)], as: UTF8.self) == "IMG_0018JPG")
        let disk = try attach(image)
        var connected = true
        defer { if connected { DiskAccessSessions.shared.release(device: disk.device); try? detach(disk) } }
        let sessions = DiskAccessSessions.shared
        let engine = resources.appendingPathComponent("engine/photorec")
        let opens = OpenCount(), readerCreations = OpenCount()

        // Refusal leaves no reusable entry. The next request can succeed.
        let denied = try DiskAccessChannel()
        let refusal = Task.detached { sessions.serve(denied.parent, attachment: disk) { FixtureReader { throw RecoveryError("cancelled") } } }
        do { _ = try DiskAccessChannel.request(on: denied.child.fileDescriptor); fatalError("Denied open accepted") }
        catch is RecoveryError {}
        let reason = await refusal.value
        precondition(reason == "cancelled" && !sessions.contains(disk))

        let mount = tmp.appendingPathComponent("mounted", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        for run in 1...2 {
            let mounted = try Commands.run("/usr/sbin/diskutil", ["mount", "readOnly", "-mountPoint", mount.path, "/dev/" + disk.device])
            precondition(mounted.status == 0, "Read-only remount must work with a retained descriptor")
            let channel = try DiskAccessChannel()
            let service = Task.detached {
                sessions.serve(channel.parent, attachment: disk) {
                    _ = readerCreations.increment()
                    return FixtureReader {
                        let attempt = opens.increment()
                        if attempt == 1 { throw POSIXError(.EBUSY) }
                        return try FileHandle(forReadingFrom: URL(fileURLWithPath: disk.rawPath))
                    }
                }
            }
            var handle: FileHandle?
            do { handle = try DiskAccessChannel.request(on: channel.child.fileDescriptor) }
            catch { throw RecoveryError("Disk request on attempt \(run) failed: \(await service.value ?? error.localizedDescription), opens \(opens.value)") }
            precondition((handle == nil) == (run == 1))
            let unmount = try Commands.run("/usr/sbin/diskutil", ["unmountDisk", "/dev/" + disk.device])
            precondition(unmount.status == 0, "Unmount must work with an already-open read-only descriptor")
            if let first = handle, sg_matches_raw_disk(first.fileDescriptor, disk.rawPath, disk.size, disk.blockSize) != 1 {
                handle = nil
            }
            if handle == nil {
                do { handle = try DiskAccessChannel.request(on: channel.child.fileDescriptor) }
                catch { throw RecoveryError("Post-unmount request failed: \(await service.value ?? error.localizedDescription)") }
            }
            try channel.child.close()
            let served = await service.value
            precondition(served == nil && readerCreations.value == 1 && sessions.contains(disk))
            guard let handle else { throw RecoveryError("Missing read-only descriptor") }
            try disk.check(handle)
            try carve(handle, engine: engine, into: tmp.appendingPathComponent("Run \(run)"), existing: existing, expected: expected)
            try handle.close()
        }
        let wrong = try FileHandle(forUpdating: image)
        do { try disk.check(wrong); fatalError("Accepted writable ordinary file as raw disk") }
        catch is RecoveryError {}
        try wrong.close()

        // Exercise the normal opener on the macOS-owned user-readable fixture.
        sessions.release(device: disk.device)
        let normal = try DiskAccessChannel()
        let service = Task.detached { sessions.serve(normal.parent, attachment: disk) }
        let direct = try DiskAccessChannel.request(on: normal.child.fileDescriptor)
        try normal.child.close()
        let result = await service.value
        precondition(result == nil && direct != nil && sessions.contains(disk))
        try direct?.close()
        try detach(disk); connected = false
        for _ in 0..<40 where sessions.contains(disk) { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(!sessions.contains(disk), "Eject/disappear must release the cached descriptor")
        let reconnected = try attach(image)
        defer { sessions.release(device: reconnected.device); try? detach(reconnected) }
        precondition(reconnected.registryID != disk.registryID && !sessions.contains(reconnected))
        do { try disk.check(); fatalError("Old attachment still valid") } catch is RecoveryError {}
        let after = try Data(contentsOf: image)
        precondition(after == before)
        print("PASS: two actual PhotoRec scans on a remounted virtual disk reuse one access session; cancellation, busy retry, descriptor identity, eject and reconnection verified")
    }

    private final class FixtureReader: DiskReader {
        let acquire: () throws -> FileHandle
        init(_ acquire: @escaping () throws -> FileHandle) { self.acquire = acquire }
        func open(_ attachment: DiskAttachment) throws -> FileHandle { try acquire() }
    }

    private final class OpenCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
    }
}
