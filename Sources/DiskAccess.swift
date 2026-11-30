import Foundation
import Darwin
import DiskArbitration
import IOKit
import Security

private func currentPOSIXError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

struct DiskAttachment: Equatable {
    let device: String
    let volumeID: String
    let registryID: UInt64
    let size: UInt64
    let blockSize: UInt32
    var rawPath: String { "/dev/r" + device }
    static let changed = "硬碟連線已改變，請重新選擇來源。"

    init(_ disk: RecoveryDisk) throws {
        let name = disk.device
        guard name.hasPrefix("disk"), !name.dropFirst(4).isEmpty,
              name.dropFirst(4).allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let size = UInt64(exactly: disk.size), size > 0,
              let block = UInt32(exactly: disk.blockSize), block > 0 else { throw RecoveryError(Self.changed) }
        device = name; volumeID = disk.id; self.size = size; blockSize = block
        registryID = try Self.registryID(of: name)
    }

    private static func registryID(of name: String) throws -> UInt64 {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard service != 0 else { throw RecoveryError(changed) }
        defer { IOObjectRelease(service) }
        var id: UInt64 = 0
        guard IOObjectConformsTo(service, "IOMedia") != 0,
              IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, id != 0 else { throw RecoveryError(changed) }
        return id
    }

    func check(_ handle: FileHandle? = nil) throws {
        guard try Self.registryID(of: device) == registryID else { throw RecoveryError(Self.changed) }
        if let handle, sg_matches_raw_disk(handle.fileDescriptor, rawPath, size, blockSize) != 1 {
            throw RecoveryError(Self.changed)
        }
    }
}

// Only the calling app and its own worker inherit these anonymous endpoints.
struct DiskAccessChannel {
    let parent: FileHandle
    let child: FileHandle

    init() throws {
        var sockets: [Int32] = [-1, -1]
        guard sg_disk_socket_pair(&sockets) == 0 else { throw currentPOSIXError() }
        parent = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
    }

    enum Packet: UInt8 { case request = 1, granted, busy, refused }

    static func send(_ packet: Packet, descriptor: Int32 = -1, to socket: Int32) throws {
        guard sg_send_disk_packet(socket, packet.rawValue, descriptor) == 0 else { throw currentPOSIXError() }
    }

    static func receive(from socket: Int32) throws -> (UInt8, FileHandle?) {
        var byte: UInt8 = 0, fd: Int32 = -1
        guard sg_receive_disk_packet(socket, &byte, &fd) == 0 else { throw currentPOSIXError() }
        return (byte, fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil)
    }

    static func request(on socket: Int32) throws -> FileHandle? {
        try send(.request, to: socket)
        let (byte, handle) = try receive(from: socket)
        if byte == Packet.busy.rawValue && handle == nil { return nil }
        guard byte == Packet.granted.rawValue, let handle else { throw RecoveryError("未取得來源硬碟的唯讀存取權。") }
        return handle
    }

    // End the worker's authorization channel while keeping stdin open for subprocesses.
    static func releaseStandardInput() throws {
        // Foundation's FileHandle.nullDevice does not vend an OS file descriptor.
        let null = Darwin.open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard null >= 0 else { throw currentPOSIXError() }
        defer { Darwin.close(null) }
        guard dup2(null, STDIN_FILENO) >= 0 else { throw currentPOSIXError() }
    }
}

protocol DiskReader: AnyObject {
    func open(_ attachment: DiskAttachment) throws -> FileHandle
}

// A raw device vnode may be revoked when the filesystem is remounted. Keep
// the named read right for that attachment so authopen can reopen it.
private final class SystemDiskReader: DiskReader {
    private var grant: AuthorizationRef?
    deinit { if let grant { AuthorizationFree(grant, []) } }

    func open(_ attachment: DiskAttachment) throws -> FileHandle {
        let path = attachment.rawPath
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
        let code = errno
        guard code == EACCES || code == EPERM else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }

        if grant == nil {
            var ref: AuthorizationRef?
            try check(AuthorizationCreate(nil, nil, [], &ref))
            guard let ref else { throw RecoveryError("無法取得系統授權。") }
            grant = ref
            let prompt = "允許拾光恢復唯讀掃描這顆外接硬碟。"
            let status = sg_authorize_disk_read(ref, path, prompt)
            try check(status)
        }

        guard let grant else { throw RecoveryError("無法取得系統授權。") }
        var form = AuthorizationExternalForm()
        try check(AuthorizationMakeExternalForm(grant, &form))
        let channel = try DiskAccessChannel()
        let input = Pipe(), errors = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/authopen")
        process.arguments = ["-stdoutpipe", "-extauth", path]
        process.standardInput = input; process.standardOutput = channel.child; process.standardError = errors
        process.environment = ["LC_ALL": "C"]
        // Write before spawning: this fixed-size form fits in the fresh pipe.
        try withUnsafeBytes(of: &form) { try input.fileHandleForWriting.write(contentsOf: Data($0)) }
        try input.fileHandleForWriting.close()
        try process.run()
        try channel.child.close()
        let received = try? DiskAccessChannel.receive(from: channel.parent.fileDescriptor)
        let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, let handle = received?.1 else {
            if diagnostic.localizedCaseInsensitiveContains("busy") { throw POSIXError(.EBUSY) }
            if diagnostic.contains("Operation not permitted") || diagnostic.contains("Permission denied") {
                throw RawDiskAccessDenied()
            }
            throw RecoveryError(diagnostic.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "系統未能唯讀開啟來源硬碟。")
        }
        return handle
    }

    private func check(_ status: OSStatus) throws {
        if status == errAuthorizationCanceled { throw RecoveryError("已取消本次磁碟授權。") }
        guard status == errAuthorizationSuccess else {
            throw RecoveryError("未能取得系統磁碟授權（\(status)）。")
        }
    }
}

final class DiskAccessSessions: @unchecked Sendable {
    static let shared = DiskAccessSessions()
    private let lock = NSLock()
    private struct Entry {
        let attachment: DiskAttachment
        let handle: FileHandle
        let reader: DiskReader
    }
    private var handles: [String: Entry] = [:]
    private let arbitration = DASessionCreate(nil)
    private let events = DispatchQueue(label: "tw.local.shiguang.disk-connections")

    private init() {
        guard let arbitration else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskDisappearedCallback(arbitration, kDADiskDescriptionMatchMediaWhole.takeUnretainedValue(), { disk, context in
            if let context, let name = DADiskGetBSDName(disk) {
                Unmanaged<DiskAccessSessions>.fromOpaque(context).takeUnretainedValue().release(device: String(cString: name))
            }
        }, context)
        DARegisterDiskEjectApprovalCallback(arbitration, kDADiskDescriptionMatchMediaWhole.takeUnretainedValue(), { disk, context in
            if let context, let name = DADiskGetBSDName(disk) {
                Unmanaged<DiskAccessSessions>.fromOpaque(context).takeUnretainedValue().release(device: String(cString: name))
            }
            return nil
        }, context)
        DASessionSetDispatchQueue(arbitration, events)
    }

    deinit { if let arbitration { DASessionSetDispatchQueue(arbitration, nil) } }

    func contains(_ attachment: DiskAttachment) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handles[attachment.device]?.attachment == attachment
    }

    func release(device: String) {
        lock.lock()
        handles.removeValue(forKey: device)
        lock.unlock()
    }

    private func entry(for attachment: DiskAttachment) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = handles[attachment.device], entry.attachment == attachment else {
            handles.removeValue(forKey: attachment.device)
            return nil
        }
        return entry
    }

    private func handle(for attachment: DiskAttachment, reader: DiskReader) throws -> FileHandle {
        try attachment.check()
        if let known = entry(for: attachment),
           sg_matches_raw_disk(known.handle.fileDescriptor, attachment.rawPath, attachment.size, attachment.blockSize) == 1 {
            return known.handle
        }
        let fresh = try reader.open(attachment)
        try attachment.check(fresh)
        if arbitration != nil {
            lock.lock()
            handles[attachment.device] = Entry(attachment: attachment, handle: fresh, reader: reader)
            lock.unlock()
        }
        return fresh
    }

    func previewHandle(for attachment: DiskAttachment, authorize: Bool) throws -> FileHandle {
        let known = entry(for: attachment)
        if let known, (try? attachment.check(known.handle)) != nil { return known.handle }
        if authorize { return try handle(for: attachment, reader: known?.reader ?? SystemDiskReader()) }
        try attachment.check()
        let fd = Darwin.open(attachment.rawPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw currentPOSIXError() }
        let direct = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try attachment.check(direct)
        return direct
    }

    // The worker owns the physical source lock throughout this exchange. It
    // can retry once after unmount on drivers that refuse to open mounted media.
    func serve(_ socket: FileHandle, attachment: DiskAttachment) -> String? {
        serve(socket, attachment: attachment) { SystemDiskReader() }
    }

    func serve(_ socket: FileHandle, attachment: DiskAttachment, makeReader: () -> DiskReader) -> String? {
        defer { try? socket.close() }
        let reader = entry(for: attachment)?.reader ?? makeReader()
        for attempt in 0..<2 {
            guard let (byte, extra) = try? DiskAccessChannel.receive(from: socket.fileDescriptor),
                  byte == DiskAccessChannel.Packet.request.rawValue, extra == nil else { return nil }
            do {
                let disk = try handle(for: attachment, reader: reader)
                try withExtendedLifetime(disk) {
                    try DiskAccessChannel.send(.granted, descriptor: disk.fileDescriptor, to: socket.fileDescriptor)
                }
            } catch let error as POSIXError where error.code == .EBUSY && attempt == 0 {
                do { try DiskAccessChannel.send(.busy, to: socket.fileDescriptor) }
                catch { return nil }
            } catch {
                try? DiskAccessChannel.send(.refused, to: socket.fileDescriptor)
                return error.localizedDescription
            }
        }
        return nil
    }
}
