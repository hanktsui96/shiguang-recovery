import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum AppSection: String, CaseIterable, Identifiable {
    case scan = "搜尋與恢復", results = "找回的檔案", history = "掃描紀錄"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .scan: return "externaldrive.fill"
        case .results: return "photo.on.rectangle.angled"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var section: AppSection = .scan
    @Published var disks: [RecoveryDisk] = []
    @Published var selectedDiskID: String?
    @Published var imageSource: RecoverySource?
    @Published var destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    @Published var photos = true
    @Published var videos = true
    @Published var keepBroken = false
    @Published var refreshing = false
    @Published var preparing = false
    @Published var error: String?
    @Published var job: RecoveryConfig?
    @Published var state: RecoveryState?
    @Published var previewItem: RecoveredMedia?
    @Published var index = MediaIndex(items: [], bytes: 0)
    @Published var recentJobs: [RecoveryConfig] = []
    @Published var mediaFilter: MediaKind = .photo
    @Published var search = ""
    @Published var hideThumbnails = true
    @Published var limit = 120
    @Published var indexing = false
    @Published var language = InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "zh-Hant") ?? .traditional {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "interfaceLanguage") }
    }
    @Published var existingFilter: ExistingFilter = .exclude
    @Published var comparison: ComparisonSnapshot?
    @Published var comparisonRunning = false
    @Published var photoCatalog = PhotoCatalog()
    @Published var cataloging = false
    @Published var photoYear: Int?
    @Published var photoYearStart: Int?
    @Published var photoYearEnd: Int?
    @Published var includeUnknownDates = true
    @Published var yearRangeEditor = false
    @Published var oldestFirst = true
    @Published var martianMode = UserDefaults.standard.bool(forKey: "martianMode") {
        didSet { UserDefaults.standard.set(martianMode, forKey: "martianMode") }
    }
    let demoMode = CommandLine.arguments.contains("--demo") || Bundle.main.bundleIdentifier?.hasSuffix(".preview") == true
    private var comparisonProcess: Process?
    private var lastComparisonRead = Date.distantPast
    private var comparisonReading = false
    private var lastCatalogSignature: String?
    private var lastIndexed = Date.distantPast
    private var launcher: Process?
    private var authorizing = false
    private var launchingSince: Date?

    var selectedDisk: RecoveryDisk? { disks.first { $0.id == selectedDiskID } }
    var source: RecoverySource? {
        if let imageSource { return imageSource }
        return selectedDisk.map { RecoverySource(disk: $0) }
    }
    var busy: Bool { preparing || authorizing || state?.phase.active == true }
    func t(_ key: String) -> String { I18n.text(key, language: language) }
    func decorative(_ key: String) -> String { martianMode ? MartianProfile.decorate(t(key)) : t(key) }
    func chooseLanguage(_ value: InterfaceLanguage) { language = value; martianMode = false }
    func chooseMartian(_ value: MartianProfile) { language = value.language; martianMode = true }
    func openMedia(_ item: RecoveredMedia) {
        if item.kind == .photo || item.kind == .video { previewItem = item }
        else { NSWorkspace.shared.open(item.url) }
    }
    func match(for item: RecoveredMedia) -> FileComparison? { comparison?.record(for: item) }
    func matchStatus(_ item: RecoveredMedia) -> String { match(for: item)?.status ?? "pending" }
    var photoYears: [Int] {
        Array(Set(index.items.filter { $0.kind == .photo && !$0.isThumbnail && matchStatus($0) != "existing" }.compactMap { photoCatalog.facts(for: $0)?.year })).sorted()
    }
    var comparisonCounts: (existing: Int, unmatched: Int, pending: Int) {
        var e = 0, u = 0, p = 0
        for item in index.items where (!hideThumbnails || !item.isThumbnail) && (mediaFilter == .all || item.kind == mediaFilter) {
            switch matchStatus(item) { case "existing": e += 1; case "unmatched": u += 1; default: p += 1 }
        }
        return (e, u, p)
    }
    var phaseTitle: String {
        guard let phase = state?.phase else { return t("scan") }
        return t(phase == .completed ? "complete" : phase.rawValue)
    }
    var filteredItems: [RecoveredMedia] {
        let visible = index.items.filter { item in
            let status = matchStatus(item)
            let allowed: Bool
            switch existingFilter {
            case .exclude: allowed = status != "existing"
            case .all: allowed = true
            case .existing: allowed = status == "existing"
            case .unmatched: allowed = status == "unmatched"
            case .pending: allowed = status == "pending" || status == "error"
            }
            return allowed &&
            (photoYear == nil || (item.kind == .photo && (photoYear == 0 ? photoCatalog.facts(for: item)?.year == nil : photoCatalog.facts(for: item)?.year == photoYear))) &&
            acceptsPhotoYearRange(item) &&
            (mediaFilter == .all || item.kind == mediaFilter) &&
            (!hideThumbnails || !item.isThumbnail) &&
            (search.isEmpty || item.name.localizedCaseInsensitiveContains(search)) &&
            (job?.photos != false || item.kind != .photo) &&
            (job?.videos != false || item.kind != .video)
        }
        guard oldestFirst && mediaFilter == .photo else { return visible }
        return visible.sorted { a, b in
            let da = photoCatalog.facts(for: a)?.date, db = photoCatalog.facts(for: b)?.date
            if da != db { return (da ?? "9999") < (db ?? "9999") }
            return a.modified != b.modified ? a.modified < b.modified : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    func acceptsPhotoYearRange(_ item: RecoveredMedia) -> Bool {
        guard let from = photoYearStart, let to = photoYearEnd else { return true }
        guard item.kind == .photo else { return false }
        guard let year = photoCatalog.facts(for: item)?.year else { return includeUnknownDates }
        return year >= from && year <= to
    }
    func clearPhotoYearRange() { photoYear = nil; photoYearStart = nil; photoYearEnd = nil }
    func applyPhotoYearRange(_ from: Int, _ to: Int) {
        guard from >= 1900, to <= Calendar.current.component(.year, from: Date()) + 1, from <= to else { return }
        photoYear = nil; photoYearStart = from; photoYearEnd = to
        mediaFilter = .photo; limit = 120; yearRangeEditor = false
    }
    var canResume: Bool { job?.canResume == true && !busy && state?.phase != .completed }
    var canStart: Bool { !demoMode && !busy && !comparisonRunning && source != nil && (photos || videos) }
    var destinationLabel: String { destination.lastPathComponent }

    init() {
        if demoMode {
            let demo = RecoveryDisk(device: "demo", mediaName: "DEMO", size: 2_000_000_000_000, blockSize: 512, partitionUUIDs: ["DEMO"], volumes: [DiskVolume(device: "demo", name: "家庭相簿 · DEMO", mountPoint: nil, encrypted: false, filesystem: "APFS")], spansMultipleDisks: false)
            disks = [demo]; selectedDiskID = demo.id
            destination = URL(fileURLWithPath: "/DEMO/拾光相簿")
            section = .scan
            return
        }
        if !FileManager.default.fileExists(atPath: destination.path) {
            destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        }
        if let saved = UserDefaults.standard.string(forKey: "destination"), FileManager.default.fileExists(atPath: saved) {
            destination = URL(fileURLWithPath: saved, isDirectory: true)
        }
        loadRecentJobs()
        if let running = recentJobs.first(where: { JobFiles.isRunning($0.jobURL) }) ?? recentJobs.first { selectJob(running) }
        refreshDisks()
    }

    func refreshDisks() {
        guard !demoMode, !refreshing else { return }
        refreshing = true
        Task {
            do {
                let found = try await Task.detached(priority: .userInitiated) { try DiskInventory.externalDisks() }.value
                disks = found
                if selectedDiskID == nil || !found.contains(where: { $0.id == selectedDiskID }) {
                    selectedDiskID = nil
                }
            } catch { self.error = error.localizedDescription }
            refreshing = false
        }
    }

    func chooseDisk(_ disk: RecoveryDisk) {
        guard !busy else { return }
        selectedDiskID = disk.id
        imageSource = nil
        UserDefaults.standard.set(disk.id, forKey: "preferredSourceID")
    }

    func chooseImage() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = t("image")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let image = try RecoverySource.image(url)
                _ = try image.checkedImageURL()
                imageSource = image
                selectedDiskID = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    func chooseDestination() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = t("destination")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = destination
        if panel.runModal() == .OK, let url = panel.url {
            destination = url.resolvingSymlinksInPath()
            UserDefaults.standard.set(destination.path, forKey: "destination")
        }
    }

    func start() {
        guard canStart, let source else { return }
        preparing = true
        let dest = destination
        let p = photos, v = videos, b = keepBroken
        Task {
            do {
                let config = try await Task.detached(priority: .userInitiated) {
                    try JobFiles.prepare(source: source, destination: dest, photos: p, videos: v, keepBroken: b)
                }.value
                job = config
                state = try JobFiles.read(RecoveryState.self, from: config.stateURL)
                index = MediaIndex(items: [], bytes: 0)
                limit = 120
                remember(config)
                preparing = false
                launch(config, resume: false)
            } catch {
                self.error = error.localizedDescription
                preparing = false
            }
        }
    }

    func resume() {
        guard canResume, let job else { return }
        if ComparisonFiles.running(job.jobURL) {
            do { try ComparisonFiles.stop(job.jobURL) }
            catch { self.error = error.localizedDescription; return }
            preparing = true
            Task {
                let stopped = await Task.detached { ComparisonFiles.waitUntilStopped(job.jobURL) }.value
                preparing = false
                comparisonRunning = !stopped
                if stopped { resumeReady(job) }
                else { error = t("stop_compare") + ": " + t("pending") }
            }
            return
        }
        resumeReady(job)
    }

    private func resumeReady(_ job: RecoveryConfig) {
        do {
            let pause = job.jobURL.appendingPathComponent("暫停請求")
            if FileManager.default.fileExists(atPath: pause.path) { try FileManager.default.removeItem(at: pause) }
            launch(job, resume: true)
        } catch { self.error = error.localizedDescription }
    }

    private func launch(_ config: RecoveryConfig, resume: Bool) {
        let fallback = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("RecoveryWorker")
        let worker = Bundle.main.url(forAuxiliaryExecutable: "RecoveryWorker") ?? fallback
        let diagnostic = "bundle=\(Bundle.main.bundleURL.path)\nexecutable=\(Bundle.main.executableURL?.path ?? "nil")\nworker=\(worker.path)\nsourceDevice=\(config.source.isDevice)\nresume=\(resume)\n"
        try? Data(diagnostic.utf8).write(to: config.jobURL.appendingPathComponent("啟動診斷.txt"), options: .atomic)
        guard FileManager.default.isExecutableFile(atPath: worker.path) else {
            failLaunch(config, "找不到可執行的掃描助手：\(worker.path)")
            return
        }
        launchingSince = Date()
        if config.source.isDevice {
            let bootstrap: URL
            do { bootstrap = try JobFiles.launchConfig(config) }
            catch { failLaunch(config, error.localizedDescription); return }
            authorizing = true
            state?.phase = .authorizing
            state?.message = "macOS 將要求管理員授權，以唯讀方式讀取來源硬碟。密碼只會交給系統。"
            let logfile = config.jobURL.appendingPathComponent("啟動記錄.log")
            // Keep the authorization shell attached. macOS may reap background
            // children when the short-lived authorization command returns.
            // The system authorization shell must not touch removable volumes.
            // The helper receives an internal bootstrap and drops uid before
            // creating status, logs, or recovered output on the chosen drive.
            let command = shellQuote(worker.path) + " --config " + shellQuote(bootstrap.path) + (resume ? " --resume" : "")
            // Use a quoted AppleScript string and independently shell-quoted paths.
            let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let script = "with timeout of 864000 seconds\ndo shell script \"\(literal)\" with administrator privileges with prompt \"拾光恢復需要唯讀掃描你選擇的外接硬碟，結果會儲存到另一顆磁碟。\"\nend timeout"
            Task {
                do {
                    let result = try await Task.detached { try Commands.run("/usr/bin/osascript", ["-e", script]) }.value
                    authorizing = false
                    let reply = "\nAppleScript exit=\(result.status)\n\(result.text)\n"
                    if let handle = try? FileHandle(forWritingTo: config.jobURL.appendingPathComponent("啟動診斷.txt")) {
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: Data(reply.utf8))
                        try? handle.close()
                    }
                    if let final = try? JobFiles.read(RecoveryState.self, from: config.stateURL), final.pid > 0, !final.phase.active {
                        state = final
                        refreshIndex(force: true)
                    } else if result.status != 0 {
                        let text: String
                        if result.text.contains("Operation not permitted") {
                            text = "macOS 的隱私權保護阻止了外接磁碟存取。請到系統設定 → 隱私權與安全性 → 完整磁碟存取權，加入並開啟「拾光恢復.app」，結束並重新開啟程式後再按重新啟動掃描。"
                        } else if result.text.contains("-128") {
                            text = "系統授權已取消，尚未開始讀取硬碟。"
                        } else {
                            text = "系統未允許啟動掃描：\(result.text.prefix(500))"
                        }
                        let details = (try? String(contentsOf: logfile, encoding: .utf8))?.nilIfEmpty
                        failLaunch(config, result.text.contains("Operation not permitted") ? text : details.map { "掃描助手未能啟動：\($0.suffix(700))" } ?? text)
                    } else { poll(forceIndex: true) }
                } catch {
                    authorizing = false
                    failLaunch(config, "無法啟動系統授權：\(error.localizedDescription)")
                }
            }
        } else {
            let process = Process()
            process.executableURL = worker
            process.arguments = ["--config", config.configURL.path] + (resume ? ["--resume"] : [])
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.poll(forceIndex: true) } }
            launcher = process
            state?.phase = .preparing
            state?.message = "正在開啟原始磁碟映像。"
            do { try process.run() }
            catch { failLaunch(config, "無法啟動掃描助手：\(error.localizedDescription)") }
        }
    }

    private func failLaunch(_ config: RecoveryConfig, _ message: String) {
        state = RecoveryState(phase: .failed, message: message, total: config.source.size)
        try? JobFiles.write(state!, to: config.stateURL)
        error = message
    }

    func retry() {
        guard !busy, let job, !job.canResume, !JobFiles.isRunning(job.jobURL) else { return }
        launch(job, resume: false)
    }

    func pause() {
        guard let job, state?.phase == .scanning || state?.phase == .preparing else { return }
        do {
            try Data("pause\n".utf8).write(to: job.jobURL.appendingPathComponent("暫停請求"), options: .atomic)
            state?.phase = .pausing
            state?.message = "正在儲存掃描進度，已找回的檔案會保留。"
        } catch { self.error = error.localizedDescription }
    }

    func poll(forceIndex: Bool = false) {
        guard !demoMode, let job else { return }
        pollComparison()
        if var fresh = try? JobFiles.read(RecoveryState.self, from: job.stateURL) {
            if authorizing {
                // Authorization is complete when the worker has acquired its
                // lock; the AppleScript process then waits for the whole scan.
                if fresh.pid > 0 && JobFiles.isRunning(job.jobURL) { authorizing = false }
                else { return }
            }
            if fresh.phase.active && !JobFiles.isRunning(job.jobURL), Date().timeIntervalSince(launchingSince ?? .distantPast) > 8 {
                fresh.phase = .interrupted
                fresh.message = job.canResume ? "上次掃描已中斷，進度檔仍在，可繼續掃描。" : "掃描程序未在執行。已找回的檔案仍在結果資料夾。"
            }
            let wasActive = state?.phase.active ?? false
            if state != fresh { state = fresh }
            if wasActive && !fresh.phase.active { refreshIndex(force: true) }
        }
        if forceIndex || (busy && Date().timeIntervalSince(lastIndexed) > 6) { refreshIndex(force: forceIndex) }
    }

    func refreshIndex(force: Bool = false) {
        guard !indexing, let job else { return }
        indexing = true
        lastIndexed = Date()
        let id = job.id
        Task {
            let updated = await Task.detached(priority: .utility) { MediaIndex.read(job.jobURL) }.value
            if self.job?.id == id { index = updated; refreshPhotoCatalog() }
            indexing = false
        }
    }

    func selectJob(_ config: RecoveryConfig) {
        if (busy || comparisonRunning) && job?.id != config.id { return }
        job = config
        state = try? JobFiles.read(RecoveryState.self, from: config.stateURL)
        imageSource = config.source.disk == nil ? config.source : nil
        selectedDiskID = config.source.disk?.id
        destination = config.jobURL.deletingLastPathComponent().deletingLastPathComponent()
        section = .results
        index = MediaIndex(items: [], bytes: 0)
        limit = 120
        launchingSince = nil
        comparison = nil
        photoCatalog = PhotoCatalog.read(config.jobURL)
        clearPhotoYearRange()
        lastCatalogSignature = nil
        lastComparisonRead = .distantPast
        poll(forceIndex: true)
    }

    func newScan() {
        guard !busy && !comparisonRunning else { return }
        job = nil
        state = nil
        index = MediaIndex(items: [], bytes: 0)
        imageSource = nil
        selectedDiskID = nil
        comparison = nil
        photoCatalog = PhotoCatalog()
        clearPhotoYearRange()
        lastCatalogSignature = nil
        section = .scan
    }

    func openExistingJob() {
        guard !demoMode, !busy, !comparisonRunning else { return }
        let panel = NSOpenPanel()
        panel.title = t("open_job")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let config = try JobFiles.read(RecoveryConfig.self, from: url.appendingPathComponent("工作設定.json"))
                guard config.jobURL.standardizedFileURL == url.standardizedFileURL else { throw RecoveryError("工作資料夾已搬移。繼續掃描需要原來的路徑；已有檔案可直接在 Finder 開啟。") }
                guard config.ownerUID == getuid() else { throw RecoveryError("這個工作由其他使用者建立。") }
                remember(config)
                selectJob(config)
            } catch { self.error = error.localizedDescription }
        }
    }

    func mountSourceReadOnly() {
        guard !busy, let expected = (job?.source.disk ?? selectedDisk) else { return }
        preparing = true
        Task {
            do {
                let message = try await Task.detached {
                    let disk = try DiskInventory.resolve(expected)
                    var messages: [String] = []
                    for volume in disk.volumes {
                        let result = try Commands.run("/usr/sbin/diskutil", ["mount", "readOnly", "/dev/\(volume.device)"])
                        guard result.status == 0 else { throw RecoveryError("無法以唯讀方式掛載：\(result.text.prefix(300))") }
                        messages.append(volume.name)
                    }
                    return "已以唯讀方式掛載：" + messages.joined(separator: "、")
                }.value
                state?.remountMessage = message
                refreshDisks()
            } catch { self.error = error.localizedDescription }
            preparing = false
        }
    }

    func openFolder() { if let job { NSWorkspace.shared.open(job.jobURL) } }

    func pollComparison() {
        guard let job, !comparisonReading, Date().timeIntervalSince(lastComparisonRead) >= 3 else { return }
        comparisonReading = true
        lastComparisonRead = Date()
        let id = job.id
        Task {
            let result = await Task.detached(priority: .utility) { (ComparisonFiles.read(job.jobURL), ComparisonFiles.running(job.jobURL)) }.value
            if self.job?.id == id {
                if comparison?.updated != result.0?.updated { comparison = result.0 }
                if comparisonRunning != result.1 { comparisonRunning = result.1 }
                refreshPhotoCatalog()
            }
            comparisonReading = false
        }
    }

    func startComparison() {
        guard !busy, let job, job.source.isDevice else { return }
        if ComparisonFiles.running(job.jobURL) { lastComparisonRead = .distantPast; pollComparison(); return }
        guard let script = Bundle.main.url(forResource: "compare_embedded", withExtension: "py") else { error = "compare_embedded.py"; return }
        do {
            let stop = job.jobURL.appendingPathComponent("停止檔案比對")
            if FileManager.default.fileExists(atPath: stop.path) { try FileManager.default.removeItem(at: stop) }
            let log = job.jobURL.appendingPathComponent("比對記錄.log")
            if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: log)
            _ = try handle.seekToEnd()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [script.path, "--config", job.configURL.path]
            process.standardOutput = handle
            process.standardError = handle
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { [weak self] result in
                try? handle.close()
                let failure: String? = result.terminationStatus == 0 ? nil : (try? String(contentsOf: log, encoding: .utf8)).map { String($0.suffix(1200)) }
                Task { @MainActor in
                    self?.lastComparisonRead = .distantPast; self?.pollComparison()
                    if let failure, !failure.isEmpty { self?.error = failure }
                }
            }
            comparisonProcess = process
            try process.run()
            comparisonRunning = true
            lastComparisonRead = .distantPast
            pollComparison()
        } catch { self.error = error.localizedDescription }
    }

    func stopComparison() {
        guard let job else { return }
        do { try ComparisonFiles.stop(job.jobURL) }
        catch { self.error = error.localizedDescription }
    }
    func refreshPhotoCatalog() {
        guard !demoMode, !cataloging, !busy, !comparisonRunning, comparison?.phase == "complete", let job else { return }
        let items = index.items.filter { $0.kind == .photo && !$0.isThumbnail && matchStatus($0) != "existing" }
        let signature = "\(job.id):\(items.count):\(comparison?.updated ?? 0)"
        guard lastCatalogSignature != signature else { return }
        lastCatalogSignature = signature
        cataloging = true
        let cache = photoCatalog, id = job.id
        Task {
            let updated = await Task.detached(priority: .utility) { PhotoCatalog.build(items, job: job.jobURL, cached: cache) }.value
            if self.job?.id == id { photoCatalog = updated }
            cataloging = false
        }
    }
    func openLog() {
        if let job {
            let file = job.jobURL.appendingPathComponent("引擎輸出.log")
            if FileManager.default.fileExists(atPath: file.path) { NSWorkspace.shared.open(file) }
            else { NSWorkspace.shared.open(job.jobURL) }
        }
    }

    private func remember(_ config: RecoveryConfig) {
        recentJobs.removeAll { $0.id == config.id }
        recentJobs.insert(config, at: 0)
        recentJobs = Array(recentJobs.prefix(40))
        UserDefaults.standard.set(recentJobs.map { $0.configURL.path }, forKey: "recentJobs")
    }

    private func loadRecentJobs() {
        let paths = UserDefaults.standard.stringArray(forKey: "recentJobs") ?? []
        recentJobs = paths.compactMap { try? JobFiles.read(RecoveryConfig.self, from: URL(fileURLWithPath: $0)) }.filter { $0.ownerUID == getuid() }
    }
}
