// SPDX-License-Identifier: GPL-2.0-or-later
import Combine
import Foundation

private final class DiskReads: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [RecoveryDisk] = []
    private var count = 0
    private var fail = false
    let entered = DispatchSemaphore(value: 0)
    let releaseFirst = DispatchSemaphore(value: 0)

    func set(_ disks: [RecoveryDisk], fail: Bool = false) {
        lock.lock()
        value = disks
        self.fail = fail
        lock.unlock()
    }

    func read() throws -> [RecoveryDisk] {
        lock.lock()
        count += 1
        let result = value, first = count == 1, failure = fail
        lock.unlock()
        if first {
            entered.signal()
            guard releaseFirst.wait(timeout: .now() + 8) == .success else { throw RecoveryError("Timed out awaiting fixture event") }
        }
        if failure { throw RecoveryError("Fixture disk vanished during enumeration") }
        return result
    }
}

@main
enum LiveDriveChecks {
    @MainActor static func main() async throws {
        let reads = DiskReads()
        let units = PassthroughSubject<Void, Never>()
        let first = RecoveryDisk(device: "disk501", mediaName: "old", size: 1_000_000, blockSize: 512, partitionUUIDs: ["ONE"],
                                 volumes: [], spansMultipleDisks: false)
        var attached = RecoveryDisk(device: "disk502", mediaName: "new", size: 2_000_000, blockSize: 512, partitionUUIDs: ["TWO"],
                                    volumes: [], spansMultipleDisks: false)
        reads.set([first])
        let model = AppModel(emptyWorkspace: true)
        let workspace = RecoveryWorkspace(model: model, diskChanges: units.eraseToAnyPublisher(), readDisks: { try reads.read() })

        let began = await Task.detached { reads.entered.wait(timeout: .now() + 5) == .success }.value
        precondition(began && model.refreshing)
        // An insertion arrives while the first diskutil snapshot is being read.
        reads.set([first, attached])
        units.send(())
        reads.releaseFirst.signal()
        await workspace.waitForDiskRefresh()
        precondition(model.disks == [first, attached] && !model.refreshing)
        model.chooseDisk(attached)
        let draft = workspace.current
        precondition(draft.selectedDisk?.device == attached.device && draft.canStart && draft.job == nil)

        attached.volumes = [DiskVolume(device: "disk502s1", name: "mounted", mountPoint: "/Volumes/Fixture", encrypted: false, filesystem: "APFS")]
        reads.set([first, attached])
        units.send(())
        await workspace.waitForDiskRefresh()
        precondition(workspace.current === draft && draft.selectedDisk == attached && draft.selectedDisk?.volumes.first?.mountPoint != nil)

        attached.volumes[0].mountPoint = nil
        reads.set([first, attached])
        units.send(())
        await workspace.waitForDiskRefresh()
        precondition(draft.selectedDisk == attached && draft.selectedDisk?.volumes.count == 1 && draft.selectedDisk?.volumes.first?.mountPoint == nil)

        reads.set([first], fail: true)
        units.send(())
        await workspace.waitForDiskRefresh()
        precondition(draft.disks == [first, attached] && draft.error == nil)

        reads.set([first])
        units.send(())
        await workspace.waitForDiskRefresh()
        precondition(draft.disks == [first] && draft.selectedDiskID == nil && !draft.canStart)
        draft.chooseDisk(attached) // stale AX/View action cannot select a disconnected device
        precondition(draft.selectedDisk == nil)
        print("PASS disk arrival during enumeration, selectable new source, mount/unmount state, transient read error and safe deselection after eject")
    }
}
