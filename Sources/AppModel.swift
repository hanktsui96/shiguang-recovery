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
    @Published private(set) var showingOpening: Bool
    weak var workspace: RecoveryWorkspace?
    private let preferences: UserDefaults
    private var favoritesRoot: URL?
    let albumOnly: Bool
    private(set) var workspaceLoaded = false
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
    @Published var job: RecoveryConfig? {
        didSet {
            if job?.id != oldValue?.id || job?.jobPath != oldValue?.jobPath {
                browser = nil; galleryAnchor = nil
                favoritesRoot = job.map { config in
                    // Directory enumeration uses physical paths (e.g. /private/var),
                    // even when the recovery folder was opened through an alias.
                    guard let path = realpath(config.jobPath, nil) else { return config.jobURL }
                    defer { free(path) }
                    return URL(fileURLWithPath: String(cString: path), isDirectory: true)
                }
                favorites = savedFavorites()
                favoritesOnly = false
                results = ResultsProjection()
                limit = Self.pageSize
            }
            scheduleResults()
        }
    }
    @Published var state: RecoveryState?
    @Published private(set) var browser: MediaBrowserCursor?
    @Published private(set) var galleryAnchor: String?
    @Published private(set) var favorites: Set<String> = []
    @Published var favoritesOnly = false { didSet { scheduleResults(resetPage: true) } }
    var previewItem: RecoveredMedia? { browser?.current }
    @Published var index = MediaIndex(items: [], bytes: 0) { didSet { mediaRevision &+= 1; libraryChanged() } }
    @Published var recentJobs: [RecoveryConfig] = []
    @Published var mediaFilter: MediaKind = .photo { didSet { scheduleResults(resetPage: true); refreshVideoCatalog() } }
    @Published var search = "" { didSet { scheduleResults(debounce: true, resetPage: true) } }
    @Published var hideThumbnails = true { didSet { scheduleResults(resetPage: true) } }
    static let pageSize = 120
    @Published private(set) var limit = AppModel.pageSize
    @Published var indexing = false
    @Published var language = InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "zh-Hant") ?? .traditional {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "interfaceLanguage") }
    }
    @Published var existingFilter: ExistingFilter = .exclude { didSet { scheduleResults(resetPage: true) } }
    @Published var comparison: ComparisonSnapshot? { didSet { libraryChanged() } }
    @Published var comparisonRunning = false
    @Published var photoCatalog = PhotoCatalog() { didSet { libraryChanged() } }
    @Published var videoCatalog = VideoCatalog() { didSet { libraryChanged() } }
    @Published var videoCataloging = false
    @Published var cataloging = false
    @Published var selectedYear: Int? { didSet { scheduleResults(resetPage: true) } }
    @Published var yearStart: Int? { didSet { scheduleResults(resetPage: true) } }
    @Published var yearEnd: Int? { didSet { scheduleResults(resetPage: true) } }
    @Published var includeUnknownDates = true { didSet { scheduleResults(resetPage: true) } }
    @Published var yearRangeEditor = false
    @Published var oldestFirst = true { didSet { scheduleResults(resetPage: true) } }
    @Published private(set) var results = ResultsProjection()
    @Published private(set) var resultsUpdating = false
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
    private let resultsEngine = ResultsEngine()
    private var resultsTask: Task<Void, Never>?
    private var libraryRevision = 0
    private var mediaRevision = 0
    private var resultsGeneration = 0
    private var polling = false
    private var lastIndexedFound: Int?
    private var lastComparisonStamp: ComparisonFiles.Stamp?
    private var videoCatalogTask: Task<Void, Never>?
    private var lastVideoCatalogSignature: String?
    private var loadingSavedCatalogs = false
    private var savedCatalogJob: String?

    private func libraryChanged() { libraryRevision &+= 1; scheduleResults() }
    private func scheduleResults(debounce: Bool = false, resetPage: Bool = false) {
        if resetPage && limit != Self.pageSize { limit = Self.pageSize }
        resultsGeneration &+= 1
        let generation = resultsGeneration, revision = libraryRevision
        let inputIndex = index, inputComparison = comparison, inputCatalog = photoCatalog, inputVideos = videoCatalog
        let filter = ResultsFilter(media: mediaFilter, existing: existingFilter, hideThumbnails: hideThumbnails, search: search,
            year: selectedYear, fromYear: yearStart, toYear: yearEnd, includeUnknown: includeUnknownDates,
            oldestFirst: oldestFirst, photosAllowed: job?.photos != false, videosAllowed: job?.videos != false,
            favorites: favoritesOnly ? favorites : nil)
        resultsTask?.cancel()
        if !resultsUpdating { resultsUpdating = true }
        let engine = resultsEngine
        resultsTask = Task { [weak self] in
            if debounce { try? await Task.sleep(nanoseconds: 150_000_000) }
            else { await Task.yield() }
            guard !Task.isCancelled else { return }
            let value = await engine.project(index: inputIndex, comparison: inputComparison, catalog: inputCatalog, videos: inputVideos, revision: revision, filter: filter)
            guard let self, !Task.isCancelled, self.resultsGeneration == generation, let value else { return }
            self.results = value; self.resultsUpdating = false; self.resultsTask = nil
        }
    }
    func waitForResults() async {
        while let task = resultsTask { await task.value }
    }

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
        guard item.kind == .photo || item.kind == .video else { NSWorkspace.shared.open(item.url); return }
        galleryAnchor = nil
        if let position = results.previewPositions[item.id] {
            browser = MediaBrowserCursor(items: results.items, offsets: results.previewOffsets, position: position,
                                         favoritesOnly: favoritesOnly, openedID: item.id)
        } else {
            browser = MediaBrowserCursor(items: [item], offsets: [0], position: 0, favoritesOnly: favoritesOnly, openedID: item.id)
        }
    }
    func movePreview(by step: Int) {
        guard let cursor = browser, (step == -1 && cursor.hasPrevious) || (step == 1 && cursor.hasNext) else { return }
        browser?.position += step
    }
    func closePreview() {
        guard let cursor = browser else { return }
        browser = nil
        let id = cursor.current.id
        if id != cursor.openedID, let position = results.previewPositions[id] {
            let page = results.previewOffsets[position] / Self.pageSize + 1
            if page * Self.pageSize > limit { limit = page * Self.pageSize }
            galleryAnchor = id
        }
    }
    func loadNextPage(after boundary: Int) {
        guard !resultsUpdating, boundary == limit, boundary < results.items.count else { return }
        limit += Self.pageSize
    }
    private func savedFavorites() -> Set<String> {
        guard let job, let favoritesRoot else { return [] }
        let prefix = "mediaFavorite." + job.id + "/"
        return Set(preferences.dictionaryRepresentation().compactMap { key, value in
            guard key.hasPrefix(prefix), value as? Bool == true else { return nil }
            return favoritesRoot.appendingPathComponent(String(key.dropFirst(prefix.count))).path
        })
    }
    func refreshFavorites() {
        guard job != nil else { return }
        let saved = savedFavorites()
        if saved != favorites {
            favorites = saved
            if var cursor = browser, cursor.favoritesOnly {
                let currentOffset = cursor.offsets[cursor.position]
                cursor.offsets = cursor.offsets.filter { saved.contains(cursor.items[$0].id) }
                if cursor.offsets.isEmpty { browser = nil }
                else {
                    cursor.position = cursor.offsets.firstIndex { $0 >= currentOffset } ?? (cursor.offsets.count - 1)
                    browser = cursor
                }
            }
            if favoritesOnly { scheduleResults() }
        }
    }
    func toggleFavorite(_ item: RecoveredMedia) {
        let id = item.id
        let removing = favorites.contains(id)
        if removing { favorites.remove(id) } else { favorites.insert(id) }
        if let job, let favoritesRoot {
            let prefix = favoritesRoot.path + "/"
            // Independent keys let another window mark a different file concurrently.
            if id.hasPrefix(prefix) {
                let key = "mediaFavorite." + job.id + "/" + id.dropFirst(prefix.count)
                if removing { preferences.removeObject(forKey: key) } else { preferences.set(true, forKey: key) }
            }
        }
        if removing, var cursor = browser, cursor.favoritesOnly, cursor.current.id == id {
            cursor.offsets.remove(at: cursor.position)
            if cursor.offsets.isEmpty { browser = nil }
            else { cursor.position = min(cursor.position, cursor.offsets.count - 1); browser = cursor }
        }
        if favoritesOnly { scheduleResults() }
    }
    func match(for item: RecoveredMedia) -> FileComparison? { comparison?.record(for: item) }
    func matchStatus(_ item: RecoveredMedia) -> String { match(for: item)?.status ?? "pending" }
    func mediaDate(for item: RecoveredMedia) -> String? {
        item.kind == .video ? videoCatalog.facts(for: item)?.date : photoCatalog.facts(for: item)?.date
    }
    var mediaYears: [Int] { results.years }
    var comparisonCounts: (existing: Int, unmatched: Int, pending: Int) {
        (results.existing, results.unmatched, results.pending)
    }
    var phaseTitle: String {
        guard let phase = state?.phase else { return t("scan") }
        return t(phase == .completed ? "complete" : phase.rawValue)
    }
    var filteredItems: [RecoveredMedia] { results.items }
    func acceptsYearRange(_ item: RecoveredMedia) -> Bool {
        guard let from = yearStart, let to = yearEnd else { return true }
        let year = item.kind == .video ? videoCatalog.facts(for: item)?.year : photoCatalog.facts(for: item)?.year
        guard let year else { return includeUnknownDates }
        return year >= from && year <= to
    }
    func clearYearFilter() { selectedYear = nil; yearStart = nil; yearEnd = nil }
    func applyYearRange(_ from: Int, _ to: Int) {
        guard from >= 1900, to <= Calendar.current.component(.year, from: Date()) + 1, from <= to else { return }
        selectedYear = nil; yearStart = from; yearEnd = to
        yearRangeEditor = false
    }
    func selectYear(_ value: Int?) { clearYearFilter(); selectedYear = value }
    var canResume: Bool { job?.canResume == true && !busy && state?.phase != .completed }
    var canStart: Bool { !demoMode && job == nil && !busy && !comparisonRunning && source != nil && (photos || videos) }
    var destinationLabel: String { destination.lastPathComponent }

    init(openingDefaults: UserDefaults = .standard, emptyWorkspace: Bool = false, albumOnly: Bool = false) {
        self.preferences = openingDefaults
        self.albumOnly = albumOnly
        showingOpening = !emptyWorkspace && !openingDefaults.bool(forKey: "didFinishSummerOpening")
        if emptyWorkspace { workspaceLoaded = true }
        else if !showingOpening { loadWorkspace() }
    }

    func replayOpening() {
        browser = nil
        preferences.removeObject(forKey: "didFinishSummerOpening")
        showingOpening = true
    }

    func leaveOpening() {
        preferences.set(true, forKey: "didFinishSummerOpening")
        showingOpening = false
        loadWorkspace()
    }

    private func loadWorkspace() {
        guard !workspaceLoaded else { return }
        workspaceLoaded = true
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
        if let running = recentJobs.first(where: { JobFiles.isRunning($0.jobURL) }) ?? recentJobs.first { loadJob(running) }
        workspace?.restoreRunning()
        refreshDisks()
    }

    func refreshDisks() {
        guard !demoMode, !refreshing else { return }
        refreshing = true
        Task {
            do {
                let found = try await Task.detached(priority: .userInitiated) { try DiskInventory.externalDisks() }.value
                if let workspace { workspace.updateDisks(found) }
                else { disks = found }
            } catch { self.error = error.localizedDescription }
            refreshing = false
        }
    }

    func chooseDisk(_ disk: RecoveryDisk) {
        let choice = RecoverySource(disk: disk)
        if let workspace { workspace.choose(choice) }
        else { setDraftSource(choice) }
    }

    func setDraftSource(_ choice: RecoverySource) {
        guard !busy, job == nil else { return }
        selectedDiskID = choice.disk?.id
        imageSource = choice.isDevice ? nil : choice
        if let id = selectedDiskID { UserDefaults.standard.set(id, forKey: "preferredSourceID") }
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.title = t("image")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let image = try RecoverySource.image(url)
                _ = try image.checkedImageURL()
                if let workspace { workspace.choose(image) }
                else { setDraftSource(image) }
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
                if stopped { launch(job, resume: true) }
                else { error = t("stop_compare") + ": " + t("pending") }
            }
            return
        }
        launch(job, resume: true)
    }

    private func launch(_ config: RecoveryConfig, resume: Bool) {
        preparing = true
        Task {
            do {
                let (outputLease, attachment) = try await Task.detached(priority: .userInitiated) {
                    let lease = try ScanStorage.outputLease(for: config.jobURL, owner: config.ownerUID)
                    let attachment = try config.source.disk.map { try DiskAttachment(DiskInventory.resolve($0)) }
                    return (lease, attachment)
                }.value
                if resume {
                    let flag = config.jobURL.appendingPathComponent("暫停請求")
                    if FileManager.default.fileExists(atPath: flag.path) { try FileManager.default.removeItem(at: flag) }
                }
                try startWorker(config, resume: resume, outputLease: outputLease, attachment: attachment)
            } catch { self.error = error.localizedDescription }
            preparing = false
        }
    }

    private func startWorker(_ config: RecoveryConfig, resume: Bool, outputLease: ScanStorage, attachment: DiskAttachment?) throws {
        let previous = try? JobFiles.read(RecoveryState.self, from: config.stateURL)
        let fallback = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("RecoveryWorker")
        let worker = Bundle.main.url(forAuxiliaryExecutable: "RecoveryWorker") ?? fallback
        let diagnostic = "worker=\(worker.path)\nsourceDevice=\(config.source.isDevice)\nresume=\(resume)\n"
        let log = config.jobURL.appendingPathComponent("啟動診斷.txt")
        try? Data(diagnostic.utf8).write(to: log, options: .atomic)
        guard FileManager.default.isExecutableFile(atPath: worker.path) else {
            failLaunch(config, previous: previous, "找不到可執行的掃描助手：\(worker.path)")
            return
        }

        let process = Process(), errors = Pipe()
        process.executableURL = worker
        var arguments = ["--config", config.configURL.path]
        if resume { arguments.append("--resume") }
        let channel = try attachment.map { _ in try DiskAccessChannel() }
        defer { try? channel?.child.close() }
        var accessTask: Task<String?, Never>?
        if let attachment, let channel {
            arguments += ["--disk-attachment", String(attachment.registryID)]
            let sessions = DiskAccessSessions.shared
            let socket = channel.parent
            accessTask = Task.detached(priority: .userInitiated) {
                sessions.serve(socket, attachment: attachment)
            }
            authorizing = true
            state?.phase = sessions.contains(attachment) ? .preparing : .authorizing
            state?.message = "正在開啟已選硬碟的唯讀存取。"
        } else {
            state?.phase = .preparing
            state?.message = "正在開啟原始磁碟映像。"
        }
        process.arguments = arguments
        process.standardInput = channel?.child ?? FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let accessResult = accessTask
        process.terminationHandler = { [weak self] child in
            let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                defer { withExtendedLifetime(outputLease) {} }
                let accessError = await accessResult?.value
                guard let self else { return }
                self.authorizing = false
                if child.terminationStatus != 0, !JobFiles.isRunning(config.jobURL) {
                    let reason = accessError ?? output.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "掃描助手未能完成。"
                    try? Data((diagnostic + reason + "\n").utf8).write(to: log, options: .atomic)
                    self.failLaunch(config, previous: previous, reason)
                } else { self.poll(forceIndex: true) }
            }
        }
        launchingSince = Date()
        launcher = process
        do { try process.run() }
        catch {
            authorizing = false
            failLaunch(config, previous: previous, "無法啟動掃描助手：\(error.localizedDescription)")
        }
    }

    private func failLaunch(_ config: RecoveryConfig, previous: RecoveryState?, _ message: String) {
        let final = try? JobFiles.recordLaunchFailure(config, previous: previous, message: message)
        guard job?.id == config.id else { return }
        if let final {
            state = final
            if final.phase == .failed || final.message == message { error = final.message }
        } else if JobFiles.isRunning(config.jobURL) {
            poll()
        } else {
            state = (try? JobFiles.scanState(config)) ?? previous
            error = message
        }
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

    func poll(forceIndex: Bool = false, background: Bool = false) {
        guard !demoMode, !polling, let job else { return }
        if !background || comparisonRunning { pollComparison() }
        polling = true
        Task {
            let (loaded, running) = await Task.detached(priority: .utility) {
                (try? JobFiles.scanState(job, repairLegacy: true), JobFiles.isRunning(job.jobURL))
            }.value
            defer { polling = false }
            guard self.job?.id == job.id, var fresh = loaded else { return }
            if authorizing {
                // A worker can own the lock while its read-only open is awaiting consent.
                if fresh.phase.active && fresh.pid > 0 && running { authorizing = false }
                else { return }
            }
            if fresh.phase.active && !running, Date().timeIntervalSince(launchingSince ?? .distantPast) > 8 {
                fresh.phase = .interrupted
                fresh.message = job.canResume ? "上次掃描已中斷，進度檔仍在，可繼續掃描。" : "掃描程序未在執行。已找回的檔案仍在結果資料夾。"
            }
            let wasActive = state?.phase.active ?? false
            if state != fresh { state = fresh }
            if background { return }
            if wasActive && !fresh.phase.active { refreshIndex(force: true) }
            let interval: Double = lastIndexedFound != fresh.found ? 6 : 30
            if forceIndex || (busy && Date().timeIntervalSince(lastIndexed) > interval) { refreshIndex(force: forceIndex) }
        }
    }

    func refreshIndex(force: Bool = false) {
        guard !indexing, let job else { return }
        indexing = true
        lastIndexed = Date()
        lastIndexedFound = state?.found
        let id = job.id
        let previous = index
        Task {
            let updated: MediaIndex? = await Task.detached(priority: .utility) {
                let next = MediaIndex.read(job.jobURL)
                return next == previous ? nil : next
            }.value
            if self.job?.id == id {
                if let updated { index = updated }
                refreshPhotoCatalog()
                refreshVideoCatalog()
            }
            indexing = false
        }
    }

    func selectJob(_ config: RecoveryConfig) {
        if let workspace { workspace.show(config) }
        else { loadJob(config) }
    }
    func loadJob(_ config: RecoveryConfig, background: Bool = false) {
        if (busy || comparisonRunning) && job?.id != config.id { return }
        videoCatalogTask?.cancel(); videoCatalogTask = nil; videoCataloging = false; lastVideoCatalogSignature = nil
        job = config
        state = try? JobFiles.scanState(config)
        imageSource = config.source.disk == nil ? config.source : nil
        photos = config.photos; videos = config.videos; keepBroken = config.keepBroken
        selectedDiskID = config.source.disk?.id
        destination = config.jobURL.deletingLastPathComponent().deletingLastPathComponent()
        section = RawDiskAccessDenied.matches(state?.message ?? "") ? .scan : .results
        index = MediaIndex(items: [], bytes: 0)
        launchingSince = nil
        comparison = nil
        photoCatalog = PhotoCatalog(); videoCatalog = VideoCatalog()
        savedCatalogJob = nil; loadingSavedCatalogs = false
        clearYearFilter()
        lastCatalogSignature = nil
        lastComparisonRead = .distantPast
        lastComparisonStamp = nil
        if !background { activateJob() }
    }

    func activateJob() {
        guard !demoMode, !albumOnly, let config = job else { return }
        if savedCatalogJob != config.id {
            savedCatalogJob = config.id
            loadingSavedCatalogs = true
            Task {
                let catalogs = await Task.detached(priority: .utility) {
                    (PhotoCatalog.read(config.jobURL), VideoCatalog.read(config.jobURL))
                }.value
                guard job?.id == config.id else { return }
                photoCatalog = catalogs.0; videoCatalog = catalogs.1
                loadingSavedCatalogs = false
                refreshPhotoCatalog(); refreshVideoCatalog()
            }
        }
        refreshIndex(force: true)
        poll()
    }

    // A separate album can browse the output of an already-running version.
    // Only the recovery window owns workers and writes background catalogs.
    func browseAlbum(at folder: URL) async throws {
        guard albumOnly else { return }
        let config = try JobFiles.read(RecoveryConfig.self, from: folder.appendingPathComponent("工作設定.json"))
        guard config.ownerUID == getuid(), config.jobURL.standardizedFileURL == folder.standardizedFileURL else {
            throw RecoveryError(t("open_job"))
        }
        job = config
        mediaFilter = .all
        var lastState: RecoveryState?
        repeat {
            guard !Task.isCancelled else { return }
            let current = try? JobFiles.read(RecoveryState.self, from: config.stateURL)
            if lastState == nil || current?.found != lastState?.found || current?.phase != lastState?.phase {
                indexing = true
                let snapshot = await Task.detached(priority: .utility) {
                    (MediaIndex.read(folder), ComparisonFiles.read(folder), PhotoCatalog.read(folder), VideoCatalog.read(folder))
                }.value
                guard !Task.isCancelled else { indexing = false; return }
                index = snapshot.0; comparison = snapshot.1; photoCatalog = snapshot.2; videoCatalog = snapshot.3
                indexing = false
            }
            lastState = current
            guard current?.phase.active == true else { return }
            try await Task.sleep(for: .seconds(30))
        } while !Task.isCancelled
    }

    func newScan() {
        if let workspace { workspace.newScan(); return }
        guard !busy && !comparisonRunning else { return }
        videoCatalogTask?.cancel(); videoCatalogTask = nil; videoCataloging = false; lastVideoCatalogSignature = nil
        job = nil
        state = nil
        index = MediaIndex(items: [], bytes: 0)
        imageSource = nil
        selectedDiskID = nil
        comparison = nil
        photoCatalog = PhotoCatalog()
        videoCatalog = VideoCatalog()
        clearYearFilter()
        lastCatalogSignature = nil
        lastComparisonStamp = nil
        section = .scan
    }

    func openExistingJob() {
        guard !demoMode else { return }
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
        let output = job?.jobURL ?? destination
        preparing = true
        Task {
            do {
                let message = try await Task.detached {
                    let disk = try DiskInventory.resolve(expected)
                    let plan = try ScanStorage.plan(source: RecoverySource(disk: disk), destination: output, comparing: true)
                    try ScanStorage.prepare(plan, owner: getuid())
                    let lease = try ScanStorage(plan, owner: getuid())
                    defer { withExtendedLifetime(lease) {} }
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
        let previousStamp = lastComparisonStamp
        Task {
            let result = await Task.detached(priority: .utility) {
                let stamp = ComparisonFiles.stamp(job.jobURL)
                return (stamp, stamp == previousStamp ? nil : ComparisonFiles.read(job.jobURL), ComparisonFiles.running(job.jobURL))
            }.value
            if self.job?.id == id {
                if let snapshot = result.1 { lastComparisonStamp = result.0; comparison = snapshot }
                let running = result.2 || comparisonProcess?.isRunning == true
                if comparisonRunning != running { comparisonRunning = running }
                refreshPhotoCatalog()
                refreshVideoCatalog()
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
        guard !demoMode, !albumOnly, !loadingSavedCatalogs, !cataloging, !busy, !comparisonRunning, comparison?.phase == "complete", let job else { return }
        let signature = "\(job.id):\(mediaRevision):\(comparison?.updated ?? 0)"
        guard lastCatalogSignature != signature else { return }
        lastCatalogSignature = signature
        cataloging = true
        let cache = photoCatalog, id = job.id
        let allItems = index.items, snapshot = comparison
        Task {
            let updated = await Task.detached(priority: .utility) {
                let items = allItems.filter { $0.kind == .photo && !$0.isThumbnail && snapshot?.record(for: $0)?.status != "existing" }
                return PhotoCatalog.build(items, job: job.jobURL, cached: cache)
            }.value
            if self.job?.id == id { photoCatalog = updated }
            cataloging = false
        }
    }
    func refreshVideoCatalog() {
        guard !demoMode, !albumOnly, !loadingSavedCatalogs, !videoCataloging, [.all, .video].contains(mediaFilter), let job else { return }
        let signature = "\(job.id):\(mediaRevision)"
        guard lastVideoCatalogSignature != signature else { return }
        lastVideoCatalogSignature = signature
        videoCataloging = true
        let items = index.items, cache = videoCatalog
        videoCatalogTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { await VideoCatalog.build(items, job: job.jobURL, cached: cache) }
            let updated = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.job?.id == job.id else { return }
            self.videoCatalog = updated; self.videoCataloging = false; self.videoCatalogTask = nil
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
        if let workspace { workspace.remember(config); return }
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
