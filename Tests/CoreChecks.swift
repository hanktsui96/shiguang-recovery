import Foundation
import Darwin
@main enum Checks {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 4 && ["prepare", "prepare-catalog"].contains(args[1]) {
            let source = try RecoverySource.image(URL(fileURLWithPath: args[2]))
            let config = try JobFiles.prepare(source: source, destination: URL(fileURLWithPath: args[3]), photos: true, videos: true,
                                              keepBroken: false, catalog: args[1] == "prepare-catalog")
            print(config.configURL.path); return
        }
        if args.count == 3 && args[1] == "index" {
            let index = MediaIndex.read(URL(fileURLWithPath: args[2]))
            let result: [String: Any] = ["photos": index.photos, "videos": index.videos, "items": index.items.map { ["path": $0.url.path, "size": $0.size, "kind": $0.kind.rawValue] as [String: Any] }]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)); return
        }
        if args.count == 4 && args[1] == "live" {
            let sourceMount = URL(fileURLWithPath: args[2]).standardizedFileURL.path
            let disks = try DiskInventory.externalDisks()
            guard let disk = disks.first(where: { $0.volumes.contains(where: { $0.mountPoint == sourceMount }) }) else { throw RecoveryError("No external source at supplied mount") }
            _ = try DiskInventory.resolve(disk)
            do { try DiskInventory.ensureDifferentDisk(source: disk, destination: URL(fileURLWithPath: sourceMount)); fatalError("Same disk accepted") }
            catch let error as RecoveryError { guard error.message.contains("同一顆實體硬碟") else { throw error } }
            try DiskInventory.ensureDifferentDisk(source: disk, destination: URL(fileURLWithPath: args[3]))
            var wrong = disk; wrong.partitionUUIDs = [UUID().uuidString]
            do { _ = try DiskInventory.resolve(wrong); fatalError("Wrong identity accepted") }
            catch let error as RecoveryError { guard error.message.contains("無法唯一識別") else { throw error } }
            print("PASS: optional read-only topology, same-physical-drive rejection, different destination, changed identity"); return
        }
        let source = RecoverySource(imagePath: "/tmp/fixture.img", imageSize: 4096, imageResourceID: 1)
        let config = RecoveryConfig(id: "TEST", createdAt: Date(), ownerUID: getuid(), source: source, jobPath: "/tmp/fixture", photos: true, videos: true, keepBroken: false)
        guard config.engineCommand.contains("partition_none"), config.engineCommand.contains("mov,enable"), !config.engineCommand.contains("freespace"), !config.engineCommand.contains("write") else { fatalError("Unsafe command") }
        let hostile = "a'`touch /tmp/SHOULD_NOT_EXIST`$(id) b"
        let quoted = try Commands.run("/usr/bin/printf", ["%s", hostile])
        guard quoted.text == hostile else { fatalError("Literal process argument changed") }
        var meter = ScanSpeedMeter()
        meter.reset(offset: 600_000_000_000, pass: 0, at: 1000)
        precondition(meter.record(offset: 600_100_000_000, pass: 0, at: 1001) == 100_000_000, "Resume must exclude paused time and old bytes")
        precondition(meter.record(offset: 600_300_000_000, pass: 0, at: 1003) == 100_000_000)
        precondition(meter.value(at: 1008) == 0, "Stalled scans must clear the old speed")
        precondition(meter.record(offset: 10_000, pass: 1, at: 1009) == 0, "New passes need a new baseline")
        precondition(meter.record(offset: 20_000, pass: 1, at: 1010) == 10_000)
        precondition(meter.record(offset: 5_000, pass: 1, at: 1011) == 0, "Backward seeks must not create negative speeds")
        var state = RecoveryState(phase: .scanning, message: "", bytesPerSecond: 103_000_000)
        precondition(state.scanSpeedLabel(at: state.updatedAt) == "103.0 MB/s")
        precondition(state.scanSpeedLabel(at: state.updatedAt.addingTimeInterval(6)) == "— MB/s")
        state.phase = .paused
        precondition(state.scanSpeedLabel() == "— MB/s")
        let location = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let storage = try DiskInventory.physicalDevices(for: location)
        let mounted = try DiskInventory.mountedPhysicalDevices(containing: location)
        precondition(storage == mounted && !storage.isEmpty)
        let key = "test-" + UUID().uuidString
        let shared = ScanStorage.Plan(modes: [key: LOCK_SH], output: [])
        let exclusive = ScanStorage.Plan(modes: [key: LOCK_EX], output: [])
        try ScanStorage.prepare(shared, owner: getuid())
        let directory = try ScanStorage.directory(owner: getuid())
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent(key)) }
        do {
            let first = try ScanStorage(shared, owner: getuid()), second = try ScanStorage(shared, owner: getuid())
            defer { withExtendedLifetime((first, second)) {} }
            do { _ = try ScanStorage(exclusive, owner: getuid()); fatalError("Active output accepted as a raw source") }
            catch is RecoveryError {}
        }
        let sourceLease = try ScanStorage(exclusive, owner: getuid())
        defer { withExtendedLifetime(sourceLease) {} }
        do { _ = try ScanStorage(shared, owner: getuid()); fatalError("Active source accepted as output") }
        catch is RecoveryError {}
        print("PASS: physical topology, shared output, exclusive source and cross-job source/output conflicts")
        try checkFailedResume(source: source)
        print("PASS: recent scan throughput, resume baseline, stalled/backward/pass reset, paused and stale speed labels")
        print("PASS: read-only carving command and literal process arguments; no physical drive needed")
    }

    static func checkFailedResume(source: RecoverySource) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = RecoveryConfig(id: UUID().uuidString, createdAt: Date(), ownerUID: getuid(), source: source,
                                    jobPath: root.path, photos: true, videos: true, keepBroken: false)
        try JobFiles.prepareLock(config)
        let lock = try JobFiles.lockURL(config)
        defer { try? FileManager.default.removeItem(at: lock) }
        let checkpoint = root.appendingPathComponent("photorec.ses")
        let proof = Data("unchanged checkpoint".utf8)
        try proof.write(to: checkpoint)
        let log = root.appendingPathComponent("引擎輸出.log")
        let good = #"{"event":"progress","pass":1,"offset":3072,"total":4096,"found":9,"elapsed":17}"#
        let wrong = #"{"event":"progress","pass":2,"offset":4,"total":8,"found":1,"elapsed":1}"#
        try Data((good + "\n" + wrong + "\n{\"event\":").utf8).write(to: log)
        let failed = RecoveryState(phase: .failed, message: "macOS 的隱私權保護阻止了外接磁碟存取。", total: 4096)
        try JobFiles.write(failed, to: config.stateURL)
        let restored = try JobFiles.scanState(config, repairLegacy: true)
        let persisted = try JobFiles.read(RecoveryState.self, from: config.stateURL)
        precondition(restored == persisted && restored.phase == .paused && restored.offset == 3072 && restored.pass == 1)
        precondition(restored.found == 9 && restored.elapsed == 17 && RawDiskAccessDenied.matches(restored.message))
        let fd = open(lock.path, O_RDWR)
        precondition(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        let running = try JobFiles.recordLaunchFailure(config, previous: persisted, message: "late")
        close(fd)
        precondition(running == nil)
        let stale = try JobFiles.recordLaunchFailure(config, previous: failed, message: "stale")
        precondition(stale == persisted)
        let denied = try JobFiles.recordLaunchFailure(config, previous: persisted, message: RawDiskAccessDenied.message)
        precondition(denied?.phase == .paused && denied?.offset == 3072 && denied?.found == 9)
        let kept = try Data(contentsOf: checkpoint)
        precondition(kept == proof && !RawDiskAccessDenied.matches("儲存位置：Operation not permitted"))
        try FileManager.default.removeItem(at: checkpoint)
        try JobFiles.write(failed, to: config.stateURL)
        let fresh = try JobFiles.scanState(config, repairLegacy: true)
        precondition(fresh.phase == .failed && fresh.offset == 0)
        print("PASS: failed resume keeps counters, repairs legacy zero from the matching log, preserves checkpoint, rejects stale and simultaneous updates")
    }
}
