// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import Combine
import DiskArbitration

@MainActor
final class DiskMonitor {
    static let shared = DiskMonitor()

    private let session = DASessionCreate(nil)
    private let diskEvents = PassthroughSubject<Void, Never>()

    nonisolated static func inventory() throws -> [RecoveryDisk] {
        guard let session = DASessionCreate(nil) else { throw RecoveryError("無法讀取磁碟連線。") }
        // Listing devices and reading Disk Arbitration descriptions does not open files on the mounted volumes.
        // The worker still independently validates the chosen disk before acquiring read-only access.
        return try DiskInventory.externalDisks { device, record in
            guard let disk = DADiskCreateFromBSDName(nil, session, "/dev/" + device),
                  let description = DADiskCopyDescription(disk) as NSDictionary? else {
                throw RecoveryError(DiskAttachment.changed)
            }
            var info = record
            info["Internal"] = description[kDADiskDescriptionDeviceInternalKey] ?? record["OSInternal"]
            info["WholeDisk"] = description[kDADiskDescriptionMediaWholeKey]
            info["VirtualOrPhysical"] = "Physical" // diskutil list has already limited this inventory to external physical disks.
            info["MediaName"] = description[kDADiskDescriptionDeviceModelKey] ?? description[kDADiskDescriptionMediaNameKey]
            info["TotalSize"] = description[kDADiskDescriptionMediaSizeKey] ?? record["Size"]
            info["DeviceBlockSize"] = description[kDADiskDescriptionMediaBlockSizeKey]
            info["VolumeName"] = description[kDADiskDescriptionVolumeNameKey] ?? record["VolumeName"] ?? record["Name"]
            info["FilesystemType"] = description[kDADiskDescriptionVolumeKindKey]
            info["MountPoint"] = (description[kDADiskDescriptionVolumePathKey] as? URL)?.path
            return info
        }
    }

    private(set) lazy var changes: AnyPublisher<Void, Never> = {
        let center = NSWorkspace.shared.notificationCenter
        let names = [
            NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification
        ]
        let workspaceEvents = Publishers.MergeMany(names.map { center.publisher(for: $0).map { _ in () } })
        return diskEvents.merge(with: workspaceEvents)
            .debounce(for: .milliseconds(280), scheduler: DispatchQueue.main)
            .share()
            .eraseToAnyPublisher()
    }()

    private init() {
        guard let session else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let mediaChanged: DADiskAppearedCallback = { _, context in DiskMonitor.notify(context) }
        DARegisterDiskAppearedCallback(session, nil, mediaChanged, context)
        DARegisterDiskDisappearedCallback(session, nil, mediaChanged, context)

        // A physical device may arrive before its APFS volumes are ready.
        let keys = [
            kDADiskDescriptionVolumePathKey, kDADiskDescriptionVolumeNameKey,
            kDADiskDescriptionMediaSizeKey, kDADiskDescriptionMediaContentKey
        ] as CFArray
        DARegisterDiskDescriptionChangedCallback(session, nil, keys, { _, _, context in
            DiskMonitor.notify(context)
        }, context)
        DASessionSetDispatchQueue(session, .main)
    }

    private nonisolated static func notify(_ context: UnsafeMutableRawPointer?) {
        guard let context else { return }
        MainActor.assumeIsolated {
            Unmanaged<DiskMonitor>.fromOpaque(context).takeUnretainedValue().diskEvents.send(())
        }
    }
}
