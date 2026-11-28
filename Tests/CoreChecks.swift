import Foundation
import Darwin
@main enum Checks {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 4 && args[1] == "prepare" {
            let source = try RecoverySource.image(URL(fileURLWithPath: args[2]))
            let config = try JobFiles.prepare(source: source, destination: URL(fileURLWithPath: args[3]), photos: true, videos: true, keepBroken: false)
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
        let quoted = try Commands.run("/bin/sh", ["-c", "printf '%s' " + shellQuote(hostile)])
        guard quoted.text == hostile else { fatalError("Shell quoting failed") }
        print("PASS: read-only carving command and shell argument quoting; no physical drive needed")
    }
}
