import Foundation
import Darwin
import ImageIO

// The worker runs as the job owner. Physical sources arrive as a validated
// read-only descriptor from the GUI over an inherited anonymous socket.
final class RecoveryWorker {
    let config: RecoveryConfig
    let resume: Bool
    let attachmentID: UInt64?
    var state: RecoveryState
    let engine: Process = Process()
    var engineStarted = false
    var mountedVolumes: [DiskVolume] = []
    var lockFD: Int32 = -1
    var storageLease: ScanStorage?
    var hasLock = false
    var assertionID: IOPMAssertionID = 0
    var speedMeter = ScanSpeedMeter()
    var resultOK = false
    var receivedResult = false
    var stopReason: String?
    var stopSent = false
    var signalDelivered = false
    var stoppedAt: Date?
    var readBuffer = Data()
    var recentOutput = ""
    var logHandle: FileHandle?
    var sourceDisk: RecoveryDisk?
    var sourceHandle: FileHandle?
    let ownerGID: gid_t
    var timer: DispatchSourceTimer?
    var reader: DispatchSourceRead?
    var workerSignalSources: [DispatchSourceSignal] = []

    init(config: RecoveryConfig, resume: Bool, attachmentID: UInt64?) throws {
        self.config = config
        self.resume = resume
        self.attachmentID = attachmentID
        guard let account = getpwuid(uid_t(config.ownerUID)) else { throw RecoveryError("找不到建立工作的使用者帳戶。") }
        ownerGID = account.pointee.pw_gid
        state = RecoveryState(phase: .preparing, message: "正在核對來源與儲存磁碟。", pid: getpid(), total: config.source.size)
    }

    func saveState() {
        state.updatedAt = Date()
        do { try JobFiles.write(state, to: config.stateURL) }
        catch {
            // Losing status updates can be an early sign of a removed/full destination.
            if engine.isRunning && stopReason == nil { requestStop("儲存磁碟無法寫入，已停止掃描；請確認磁碟連接及空間。") }
        }
    }

    func dropPrivileges() throws {
        if geteuid() == 0 {
            guard setgroups(0, nil) == 0, setgid(ownerGID) == 0,
                  setuid(uid_t(config.ownerUID)) == 0, geteuid() == uid_t(config.ownerUID)
            else { throw RecoveryError("無法安全切換回目前使用者，已停止。") }
        }
    }

    private func resolveSource() throws -> RecoverySource {
        if let expected = config.source.disk {
            let live = try DiskInventory.resolve(expected)
            guard let id = attachmentID, try DiskAttachment(live).registryID == id else {
                throw RecoveryError("請從程式開啟已選硬碟的唯讀工作。")
            }
            sourceDisk = live
            let workerPath = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            try DiskInventory.ensureDifferentDisk(source: live, destination: workerPath.deletingLastPathComponent())
        } else {
            _ = try config.source.checkedImageURL()
        }
        return sourceDisk.map { RecoverySource(disk: $0) } ?? config.source
    }

    private func acquireJobLock() throws {
        let lockURL = try JobFiles.lockURL(config)
        lockFD = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryError("這個恢復工作已在執行，不能重複啟動。") }
        hasLock = true
    }

    private func openSource(allowMounted: Bool = false, keepMountedFiles: Bool = false) throws {
        if let live = sourceDisk {
            let attachment = try DiskAttachment(live)
            guard attachment.registryID == attachmentID else { throw RecoveryError(DiskAttachment.changed) }
            if keepMountedFiles {
                let before = try DiskInventory.resolve(live)
                guard try DiskAttachment(before) == attachment else { throw RecoveryError(DiskAttachment.changed) }
                if !onlyReadOnlyMounts(before) {
                    mountedVolumes = before.volumes.filter { $0.mountPoint != nil }
                    try unmount(live, attachment: attachment)
                    remountReadOnly()
                }
            }
            var handle = try DiskAccessChannel.request(on: STDIN_FILENO)
            // A system prompt can remain open while the user disconnects a disk.
            let beforeUnmount = try DiskInventory.resolve(live)
            guard try DiskAttachment(beforeUnmount) == attachment else { throw RecoveryError(DiskAttachment.changed) }
            try attachment.check(handle)
            if allowMounted, onlyReadOnlyMounts(beforeUnmount), let handle {
                mountedVolumes.removeAll { saved in
                    beforeUnmount.volumes.contains { $0.device == saved.device && $0.mountPoint != nil }
                }
                sourceHandle = handle
                try DiskAccessChannel.releaseStandardInput()
                return
            }
            let stillMounted = beforeUnmount.volumes.filter { $0.mountPoint != nil }
            let savedDevices = Set(mountedVolumes.map(\.device))
            mountedVolumes += stillMounted.filter { !savedDevices.contains($0.device) }
            if !stillMounted.isEmpty {
                try unmount(live, attachment: attachment)
            }
            try attachment.check()
            let unmounted = try DiskInventory.resolve(live)
            guard try DiskAttachment(unmounted) == attachment, unmounted.volumes.allSatisfy({ $0.mountPoint == nil }) else {
                throw RecoveryError("來源連線已變更或仍在掛載中。")
            }
            // A whole-disk filesystem can revoke existing raw descriptors on
            // mount or unmount. Reopen only after rechecking the same attachment.
            if let first = handle, sg_matches_raw_disk(first.fileDescriptor, attachment.rawPath, attachment.size, attachment.blockSize) != 1 {
                handle = nil
            }
            if handle == nil { handle = try DiskAccessChannel.request(on: STDIN_FILENO) }
            guard let handle else { throw RecoveryError("硬碟正在使用中，請稍後再試。") }
            try attachment.check(handle)
            sourceHandle = handle
            try DiskAccessChannel.releaseStandardInput()
        } else {
            let sourcePath = try config.source.checkedImageURL().path
            let fd = open(sourcePath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw RecoveryError("無法以唯讀方式開啟來源：\(String(cString: strerror(errno)))") }
            sourceHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }

    private func onlyReadOnlyMounts(_ disk: RecoveryDisk) -> Bool {
        disk.volumes.allSatisfy { volume in
            guard let path = volume.mountPoint else { return true }
            var filesystem = statfs()
            guard statfs(path, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_RDONLY) != 0 else { return false }
            let mount = withUnsafeBytes(of: filesystem.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let device = withUnsafeBytes(of: filesystem.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return mount == path && device == "/dev/" + volume.device
        }
    }

    private func unmount(_ disk: RecoveryDisk, attachment: DiskAttachment) throws {
        try attachment.check()
        let result = try Commands.run("/usr/sbin/diskutil", ["unmountDisk", "/dev/\(disk.device)"])
        guard result.status == 0 else {
            throw RecoveryError("無法卸載來源硬碟。請關閉正在使用這顆硬碟的視窗後再試。\n\(result.text.prefix(250))")
        }
    }

    private var pauseRequested: Bool {
        FileManager.default.fileExists(atPath: config.jobURL.appendingPathComponent("暫停請求").path)
    }

    func run() throws -> Never {
        try dropPrivileges()
        let checkedSource = try resolveSource()
        try DiskInventory.validateDestination(config.jobURL, source: checkedSource)
        try acquireJobLock()
        let storage = try ScanStorage.plan(source: checkedSource, destination: config.jobURL)
        if sourceDisk != nil, try DiskInventory.mountedPhysicalDevices(containing: config.jobURL) != storage.output {
            throw RecoveryError("儲存磁碟的身分已改變，請重新選擇。")
        }
        try ScanStorage.prepare(storage, owner: config.ownerUID)
        storageLease = try ScanStorage(storage, owner: config.ownerUID)
        if config.isCatalog {
            if !resume { saveState() }
            do {
                try RecoveryCatalog.prepareScan(config, live: sourceDisk, resume: resume) { pauseRequested }
                if pauseRequested { throw CancellationError() }
            }
            catch is CancellationError {
                if resume, let prior = try? JobFiles.scanState(config) { state = prior }
                state.phase = resume && config.canResume ? .paused : .interrupted
                state.message = state.phase == .paused ? "進度已儲存。可查看已找到的候選檔案。" : "掃描已停止。"
                saveState()
                exit(0)
            }
        }
        try openSource(allowMounted: config.isCatalog, keepMountedFiles: config.isCatalog)
        try JobFiles.validateForWorker(config, configURL: config.configURL)
        guard try DiskInventory.physicalDevices(for: config.jobURL) == storage.output else {
            throw RecoveryError("儲存磁碟的身分已改變，請重新選擇。")
        }
        try DiskInventory.validateDestination(config.jobURL, source: checkedSource)
        guard !resume || config.canResume else { throw RecoveryError("找不到可延續的進度檔。請建立新的掃描。") }
        if !resume && config.canResume { throw RecoveryError("此工作已有進度，請使用繼續掃描。") }
        if resume {
            try validateSession()
            if let old = try? JobFiles.scanState(config) {
                state.offset = old.offset; state.pass = old.pass
                state.found = old.found; state.elapsed = old.elapsed; state.readErrors = old.readErrors
            }
        }

        let engineURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/engine/photorec")
        guard FileManager.default.isExecutableFile(atPath: engineURL.path) else { throw RecoveryError("程式內的 PhotoRec 引擎遺失，請重新編譯或重新安裝。") }
        engine.executableURL = engineURL
        engine.currentDirectoryURL = config.jobURL
        var arguments = ["/log", "/logname", "photorec.log", "/d", "recup_dir"]
        arguments += resume ? ["/cmd", "resume", "/dev/fd/0"] : ["/cmd", "/dev/fd/0", config.engineCommand]
        engine.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["SHIGUANG_UID"] = String(config.ownerUID)
        environment["SHIGUANG_GID"] = String(ownerGID)
        environment["SHIGUANG_CATALOG"] = config.isCatalog ? "1" : nil
        environment["LC_ALL"] = "C"
        environment["HOME"] = String(cString: getpwuid(uid_t(config.ownerUID))!.pointee.pw_dir)
        engine.environment = environment
        let pipe = Pipe()
        engine.standardOutput = pipe
        engine.standardError = pipe
        engine.standardInput = sourceHandle!
        engine.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.finish() } }
        try engine.run()
        engineStarted = true
        try? sourceHandle?.close()
        sourceHandle = nil

        let outputURL = config.jobURL.appendingPathComponent("引擎輸出.log")
        if !FileManager.default.fileExists(atPath: outputURL.path) { FileManager.default.createFile(atPath: outputURL.path, contents: nil) }
        logHandle = try FileHandle(forWritingTo: outputURL)
        try logHandle?.seekToEnd()
        state.phase = .scanning
        state.enginePID = engine.processIdentifier
        if config.isCatalog {
            state.message = "唯讀搜尋中。掃描只建立候選索引。"
        } else {
            state.message = resume ? "已從上次進度繼續搜尋。找回的檔案會直接存到結果資料夾。" : "正以唯讀方式搜尋來源；找回的檔案會直接存到結果資料夾。"
        }
        speedMeter.reset(offset: state.offset, pass: state.pass, at: ProcessInfo.processInfo.systemUptime)
        saveState()

        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), "拾光恢復正在掃描硬碟" as CFString, &assertionID)

        let fd = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.readOutput(fd) }
        // Retain the read end for the lifetime of the dispatch source.
        source.setCancelHandler { _ = pipe.fileHandleForReading; try? pipe.fileHandleForReading.close() }
        reader = source
        source.resume()
        let clock = DispatchSource.makeTimerSource(queue: .main)
        clock.schedule(deadline: .now() + 0.5, repeating: 1)
        clock.setEventHandler { [weak self] in self?.tick() }
        timer = clock
        clock.resume()
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.requestStop(nil) }
            workerSignalSources.append(source)
            source.resume()
        }
        dispatchMain()
    }

    func runTransfer(_ id: UUID) throws {
        try dropPrivileges()
        guard config.isCatalog else { throw RecoveryError("此工作沒有候選索引。") }
        let requestURL = RecoveryCatalog.requestURL(id, in: config)
        try acquireJobLock()
        var requestInfo = stat()
        guard lstat(requestURL.path, &requestInfo) == 0, requestInfo.st_mode & S_IFMT == S_IFREG,
              requestInfo.st_uid == getuid(), requestInfo.st_size <= 64 * 1024 * 1024 else {
            throw RecoveryError("選取的恢復項目不符。")
        }
        let request = try JobFiles.read(CatalogTransfer.self, from: requestURL)
        var report = CatalogReceipt(destination: request.destination)
        var preview: Data?
        do {
            let items = try RecoveryCatalog.read(config, selected: request.candidates)
            guard items.count == request.candidates.count, !items.isEmpty,
                  !request.isPreview || items.count == 1 else { throw RecoveryError("選取的恢復項目已變更。") }
            let checkedSource = try resolveSource()
            let destination = request.destination?.resolvingSymlinksInPath().standardizedFileURL
            let storage = destination ?? config.jobURL
            if let destination {
                try DiskInventory.validateDestination(destination, source: checkedSource,
                    requiredBytes: RecoveryCatalog.totalBytes(items), largestFileBytes: items.map(\.size).max())
            }
            var plan = try ScanStorage.plan(source: checkedSource, destination: storage)
            for device in try DiskInventory.physicalDevices(for: config.jobURL) where plan.modes["store-" + device] == nil {
                plan.modes["store-" + device] = LOCK_SH
            }
            try ScanStorage.prepare(plan, owner: config.ownerUID)
            storageLease = try ScanStorage(plan, owner: config.ownerUID)
            let directory = destination.map { open($0.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
            defer { if directory >= 0 { close(directory) } }
            if let destination {
                var expected = stat(), opened = stat()
                guard directory >= 0, fstat(directory, &opened) == 0, lstat(destination.path, &expected) == 0,
                      opened.st_dev == expected.st_dev && opened.st_ino == expected.st_ino,
                      try DiskInventory.mountedPhysicalDevices(containing: destination) == plan.output else {
                    throw RecoveryError("儲存磁碟的身分已改變，請重新選擇。")
                }
            }
            try openSource(allowMounted: true)
            guard let sourceHandle else { throw RecoveryError("無法以唯讀方式開啟來源。") }
            let reader = CatalogReader(descriptor: sourceHandle.fileDescriptor, sourceSize: checkedSource.size,
                                       sectorSize: Int64(sourceDisk?.blockSize ?? 1))
            if request.isPreview { preview = try makePreview(items[0], with: reader) }
            else {
                for item in items {
                    if let sourceDisk { try DiskAttachment(sourceDisk).check(sourceHandle) }
                    try RecoveryCatalog.restore(item, from: reader, into: directory)
                    report.recovered.insert(item.id)
                }
            }
        } catch { report.error = error.localizedDescription }
        try? sourceHandle?.close()
        sourceHandle = nil
        remountReadOnly()
        report.remount = state.remountMessage.isEmpty ? nil : state.remountMessage
        try JobFiles.write(report, to: RecoveryCatalog.receiptURL(id, in: config))
        if let preview { try FileHandle.standardOutput.write(contentsOf: preview) }
    }

    private func makePreview(_ item: RecoveryCandidate, with reader: CatalogReader) throws -> Data {
        guard item.canPreview else { throw RecoveryError("此候選檔案需要恢復後才能完整預覽。") }
        try reader.verifySample(item)
        let data = try reader.read(item, offset: 0, count: Int(item.size))
        let options = [kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceCreateThumbnailFromImageAlways: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let output = CFDataCreateMutable(nil, 0),
              let writer = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw RecoveryError("無法預覽這個候選檔案。")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw RecoveryError("無法預覽這個候選檔案。") }
        return output as Data
    }

    func validateSession() throws {
        let session = config.jobURL.appendingPathComponent("photorec.ses")
        let attrs = try FileManager.default.attributesOfItem(atPath: session.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.intValue ?? 0 < 32_000_000,
              let text = String(data: try Data(contentsOf: session), encoding: .utf8)
        else { throw RecoveryError("進度檔不是可辨識的 PhotoRec 工作。") }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3, lines[0].hasPrefix("#"), lines[1].hasPrefix("/dev/fd/0 partition_none,"),
              lines[1].contains(",search,") else { throw RecoveryError("進度檔的來源或掃描方式不符，已取消繼續。") }
    }

    func readOutput(_ fd: Int32) {
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count <= 0 { break }
            let chunk = Data(bytes.prefix(count))
            try? logHandle?.write(contentsOf: chunk)
            readBuffer.append(chunk)
            while let newline = readBuffer.firstIndex(of: 10) {
                let line = readBuffer.prefix(upTo: newline)
                readBuffer.removeSubrange(...newline)
                consume(line)
            }
            if readBuffer.count > 1_048_576 { readBuffer.removeAll() }
        }
    }

    func consume(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        recentOutput = String((recentOutput + text + "\n").suffix(8192))
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let kind = event["event"] as? String else { return }
        if kind == "progress" {
            let offset = (event["offset"] as? NSNumber)?.int64Value ?? state.offset
            let pass = (event["pass"] as? NSNumber)?.intValue ?? 0
            state.bytesPerSecond = speedMeter.record(offset: offset, pass: pass, at: ProcessInfo.processInfo.systemUptime)
            state.offset = offset
            state.total = (event["total"] as? NSNumber)?.int64Value ?? state.total
            state.pass = pass
            state.found = max(state.found, (event["found"] as? NSNumber)?.intValue ?? 0)
            state.elapsed = (event["elapsed"] as? NSNumber)?.doubleValue ?? 0
            saveState()
        } else if kind == "read_error" {
            state.readErrors += 1
            requestStop("來源硬碟出現讀取錯誤，已停止以避免持續重試。已找回的檔案會保留；建議先用專業工具製作容錯映像。")
        } else if kind == "catalog_error" {
            requestStop("無法寫入候選索引，已停止掃描。")
        } else if kind == "result" {
            receivedResult = true
            resultOK = event["ok"] as? Bool == true
            state.found = max(state.found, (event["files"] as? NSNumber)?.intValue ?? 0)
            if !resultOK && stopReason == nil && event["stopped"] as? Bool != true {
                stopReason = "恢復引擎無法完成掃描，請查看 photorec.log。已找回的檔案保留在結果資料夾。"
            }
        }
    }

    func requestStop(_ reason: String?) {
        guard !stopSent else { return }
        stopReason = reason
        stopSent = true
        stoppedAt = Date()
        state.phase = .pausing
        state.bytesPerSecond = 0
        state.message = reason ?? "正在儲存進度，已找回的檔案會保留。"
        // The engine checks this flag at safe checkpoints and saves photorec.ses.
        signalDelivered = kill(engine.processIdentifier, SIGINT) == 0
    }

    func tick() {
        if state.phase == .scanning { state.bytesPerSecond = speedMeter.value(at: ProcessInfo.processInfo.systemUptime) }
        if stopSent && !signalDelivered { signalDelivered = kill(engine.processIdentifier, SIGINT) == 0 }
        if pauseRequested { requestStop(nil) }
        if !stopSent {
            do {
                if try DiskInventory.availableBytes(at: config.jobURL) < 536_870_912 {
                    requestStop("儲存磁碟剩餘空間低於 512MB，已停止並保留進度。請騰出空間後再繼續。")
                }
            } catch { requestStop("無法讀取儲存磁碟，已停止並保留已恢復的檔案。") }
        }
        if let date = stoppedAt, Date().timeIntervalSince(date) > 30 {
            state.message = "正在等待硬碟回應並儲存進度，請保持連接。"
        }
        saveState()
    }

    func remountReadOnly() {
        guard !mountedVolumes.isEmpty else { return }
        var failed: [String] = []
        for v in mountedVolumes {
            // Verify that the device identifier still belongs to the same source
            // after a disconnect/reconnect before issuing any mount request.
            guard let expected = sourceDisk, let fresh = try? DiskInventory.resolve(expected),
                  let attachmentID, (try? DiskAttachment(fresh).registryID) == attachmentID,
                  fresh.volumes.contains(where: { $0.device == v.device }) else { failed.append(v.name); continue }
            let mounted = try? Commands.run("/usr/sbin/diskutil", ["mount", "readOnly", "/dev/\(v.device)"])
            if mounted?.status != 0 { failed.append(v.name) }
        }
        state.remountMessage = failed.isEmpty ? "來源硬碟已重新以唯讀方式掛載。" : "部分來源卷宗保持卸載：\(failed.joined(separator: "、"))。可在程式中重新以唯讀方式掛載。"
    }

    func finish() -> Never {
        timer?.cancel()
        if let fd = reader?.handle { readOutput(Int32(fd)) }
        reader?.cancel()
        if !readBuffer.isEmpty { consume(readBuffer); readBuffer.removeAll() }
        try? logHandle?.close()
        if assertionID != 0 { IOPMAssertionRelease(assertionID) }
        if let reason = stopReason {
            state.phase = .failed
            state.message = reason
        } else if stopSent {
            state.phase = config.canResume ? .paused : .interrupted
            if config.isCatalog { state.message = config.canResume ? "進度已儲存。可查看已找到的候選檔案。" : "掃描已中斷。" }
            else { state.message = config.canResume ? "進度已儲存，隨時可繼續掃描。已找回的檔案可直接開啟。" : "掃描已中斷。已找回的檔案仍在結果資料夾。" }
        } else if engine.terminationStatus == 0 && receivedResult && resultOK {
            state.phase = .completed
            state.offset = state.total
            state.message = config.isCatalog ? "搜尋完成。請勾選要恢復的檔案。" : "搜尋完成。以下是恢復候選檔案，請開啟確認內容是否完整。"
        } else {
            state.phase = .failed
            if recentOutput.contains("Operation not permitted") || recentOutput.contains("Permission denied") {
                state.message = "macOS 阻止讀取來源。請到系統設定 → 隱私權與安全性 → 完整磁碟存取權，加入「拾光恢復」，重新開啟程式後再試。"
            } else if recentOutput.contains("syntax error") || recentOutput.contains("Syntax error") {
                state.message = "恢復引擎的指令未被接受，請查看引擎輸出.log。"
            } else {
                state.message = "引擎未正常完成（結束碼 \(engine.terminationStatus)）。請查看引擎輸出.log 與 photorec.log；已找回的檔案會保留。"
            }
        }
        remountReadOnly()
        state.bytesPerSecond = 0
        state.enginePID = 0
        saveState()
        exit(state.phase == .completed || state.phase == .paused ? 0 : 1)
    }

    func fail(_ error: Error) {
        guard hasLock, storageLease != nil else { return }
        if engine.isRunning { _ = kill(engine.processIdentifier, SIGINT); engine.waitUntilExit() }
        // Any failure after unmount still restores only a read-only mount.
        do { try dropPrivileges() } catch { return }
        remountReadOnly()
        // A failed resume did not advance the engine. Its original state must
        // still be available when the UI records the reason under the job lock.
        guard engineStarted || (attachmentID == nil && !resume && !config.canResume) else { return }
        state.phase = .failed
        state.bytesPerSecond = 0
        state.message = error.localizedDescription
        state.enginePID = 0
        saveState()
    }
}

import IOKit.pwr_mgt

@main
enum WorkerMain {
    static func main() {
        var worker: RecoveryWorker?
        do {
            let args = CommandLine.arguments
            guard let index = args.firstIndex(of: "--config"), args.indices.contains(index + 1) else {
                throw RecoveryError("Usage: RecoveryWorker --config <工作設定.json> [--resume]")
            }
            let url = URL(fileURLWithPath: args[index + 1]).standardizedFileURL
            let config = try JobFiles.read(RecoveryConfig.self, from: url)
            try JobFiles.validateForWorker(config, configURL: url)
            let attachmentID = args.firstIndex(of: "--disk-attachment").flatMap { index in
                args.indices.contains(index + 1) ? UInt64(args[index + 1]) : nil
            }
            if let index = args.firstIndex(of: "--transfer") {
                guard args.indices.contains(index + 1), let token = UUID(uuidString: args[index + 1]) else {
                    throw RecoveryError("恢復請求無效。")
                }
                try RecoveryWorker(config: config, resume: false, attachmentID: attachmentID).runTransfer(token)
                return
            }
            worker = try RecoveryWorker(config: config, resume: args.contains("--resume"), attachmentID: attachmentID)
            try worker!.run()
        } catch {
            worker?.fail(error)
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
