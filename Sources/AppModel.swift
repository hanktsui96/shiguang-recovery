import Foundation
import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers

enum AppSection: String, CaseIterable, Identifiable {
    case current = "現有媒體", scan = "搜尋與恢復", candidates = "可恢復檔案", results = "找回的檔案", history = "掃描紀錄"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .current: return "photo.stack"
        case .scan: return "externaldrive.fill"
        case .candidates: return "arrow.down.to.line"
        case .results: return "photo.on.rectangle.angled"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

@MainActor final class MediaDocument: ObservableObject, Identifiable {
    let id = UUID()
    @Published var cursor: MediaBrowserCursor
    @Published private(set) var isOpen = true
    var revealOnClose = false
    init(_ cursor: MediaBrowserCursor) { self.cursor = cursor }
    func close() { isOpen = false }
}

@MainActor
final class AppModel: ObservableObject {
    weak var workspace: RecoveryWorkspace?
    private let preferences: UserDefaults
    private var galleryFeeds = Set<AnyCancellable>()
    private weak var gallerySource: AppModel?
    private static let libraryEdit = PassthroughSubject<AppModel, Never>()
    private var favoritesRoot: URL?
    private let initialResultsFolder: URL?
    private var pendingPreviewPath: String?
    private var pendingGalleryReveal: String?
    private var browsedJobID: String?
    private(set) var canRestoreSelection = true
    @Published private(set) var loadingHistory = false
    func choseWork() { canRestoreSelection = false }
    @Published var section: AppSection = .current
    @Published var disks: [RecoveryDisk] = []
    @Published var selectedDiskID: String?
    @Published var imageSource: RecoverySource?
    @Published var destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    @Published private(set) var recordDestination: URL?
    @Published var photos = true
    @Published var videos = true
    @Published var keepBroken = false
    @Published var refreshing = false
    @Published private(set) var sourceRefresh = 0
    var sourceMediaSnapshot: (diskID: String, items: [RecoveredMedia])?
    @Published var preparing = false
    @Published var error: String?
    @Published var candidateSelection = Set<String>()
    @Published private(set) var candidatePreviewReady: String?
    @Published private(set) var transferring = false
    @Published private(set) var lastRestore: CatalogReceipt?
    @Published var job: RecoveryConfig? {
        didSet {
            if job?.id != oldValue?.id || job?.jobPath != oldValue?.jobPath {
                candidateSelection = []
                lastRestore = nil
                closeAllPreviews(); galleryAnchor = nil; pendingGalleryReveal = nil
                favoritesRoot = job.map { URL(fileURLWithPath: Self.indexedPath($0.jobURL), isDirectory: true) }
                favorites = savedFavorites()
                refreshVisionLabels()
                favoritesOnly = false
                results = ResultsProjection()
                limit = Self.pageSize
            }
            scheduleResults()
        }
    }
    @Published var state: RecoveryState?
    @Published private(set) var previewDocuments: [MediaDocument] = []
    @Published private(set) var activeDocument: MediaDocument?
    var browser: MediaBrowserCursor? { activeDocument?.cursor }
    @Published private(set) var previewOpenRequest = 0
    @Published private(set) var galleryAnchor: String?
    @Published private(set) var favorites: Set<String> = []
    @Published private(set) var visionLabels: [String: MediaLabels] = [:] { didSet { libraryChanged() } }
    @Published var favoritesOnly = false { didSet { scheduleResults(resetPage: true) } }
    var previewItem: RecoveredMedia? { browser?.current }
    @Published var index = MediaIndex(items: [], bytes: 0) { didSet { mediaRevision &+= 1; libraryChanged() } }
    @Published var recentJobs: [RecoveryConfig] = []
    @Published var mediaFilter: MediaKind = .photo { didSet { scheduleResults(resetPage: true); refreshVideoCatalog() } }
    @Published var search = "" { didSet { scheduleResults(debounce: true, resetPage: true) } }
    @Published var hideThumbnails = true { didSet { scheduleResults(resetPage: true) } }
    static let pageSize = 120
    @Published private(set) var limit = AppModel.pageSize
    private var refreshAfterMove = false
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
        let inputIndex = index, inputComparison = comparison, inputCatalog = photoCatalog, inputVideos = videoCatalog, inputLabels = visionLabels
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
            let value = await engine.project(index: inputIndex, comparison: inputComparison, catalog: inputCatalog, videos: inputVideos,
                                             labels: inputLabels, revision: revision, filter: filter)
            guard let self, !Task.isCancelled, self.resultsGeneration == generation, let value else { return }
            self.results = value; self.resultsUpdating = false; self.resultsTask = nil
            if let id = self.pendingGalleryReveal, !self.index.items.isEmpty {
                self.revealInGallery(id)
                self.pendingGalleryReveal = nil
            }
            if let path = self.pendingPreviewPath, self.browsedJobID == self.job?.id, !self.index.items.isEmpty {
                self.pendingPreviewPath = nil
                let visible = value.previewPositions[path].map { value.items[value.previewOffsets[$0]] }
                if let item = visible ?? self.index.items.first(where: { $0.id == path }) {
                    self.openMedia(item, bringForward: self.previewItem?.id != item.id)
                    self.activeDocument?.revealOnClose = true
                }
            }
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
    var busy: Bool { preparing || authorizing || transferring || state?.phase.active == true }
    func t(_ key: String) -> String { I18n.text(key, language: language) }
    func decorative(_ key: String) -> String { martianMode ? MartianProfile.decorate(t(key)) : t(key) }
    func chooseLanguage(_ value: InterfaceLanguage) { language = value; martianMode = false }
    func chooseMartian(_ value: MartianProfile) { language = value.language; martianMode = true }
    @discardableResult func openMedia(_ item: RecoveredMedia, from sequence: [RecoveredMedia]? = nil,
                                     bringForward: Bool = true, newWindow: Bool = false) -> MediaDocument? {
        guard item.kind != .all else { return nil }
        pendingPreviewPath = nil; pendingGalleryReveal = nil; galleryAnchor = nil
        let cursor: MediaBrowserCursor
        if let sequence, let position = sequence.firstIndex(where: { $0.id == item.id }) {
            cursor = MediaBrowserCursor(items: sequence, offsets: Array(sequence.indices), position: position,
                                        favoritesOnly: false, openedID: item.id)
        } else if let position = results.previewPositions[item.id] {
            cursor = MediaBrowserCursor(items: results.items, offsets: results.previewOffsets, position: position,
                                        favoritesOnly: favoritesOnly, openedID: item.id)
        } else {
            cursor = MediaBrowserCursor(items: [item], offsets: [0], position: 0, favoritesOnly: favoritesOnly, openedID: item.id)
        }
        let document: MediaDocument
        if !newWindow, let existing = previewDocuments.last(where: { $0.cursor.current.id == item.id }) {
            document = existing
            if sequence != nil || !bringForward { existing.cursor = cursor }
        } else {
            document = MediaDocument(cursor)
            previewDocuments.append(document)
        }
        if bringForward || activeDocument == nil { focusPreview(document) }
        if bringForward { previewOpenRequest &+= 1 }
        return document
    }
    func focusPreview(_ document: MediaDocument) {
        if document.isOpen && activeDocument !== document { activeDocument = document }
    }
    func movePreview(by step: Int, in requested: MediaDocument? = nil) {
        guard let doc = requested ?? activeDocument, doc.isOpen,
              (step == -1 && doc.cursor.hasPrevious) || (step == 1 && doc.cursor.hasNext) else { return }
        doc.cursor.position += step
    }
    func closePreview(_ requested: MediaDocument? = nil) {
        guard let doc = requested ?? activeDocument, doc.isOpen else { return }
        let cursor = doc.cursor, id = cursor.current.id
        doc.close()
        previewDocuments.removeAll { $0 === doc }
        if activeDocument === doc { activeDocument = previewDocuments.last }
        if pendingPreviewPath == id { pendingPreviewPath = nil }
        if doc.revealOnClose || id != cursor.openedID {
            if results.previewPositions[id] == nil && (indexing || resultsUpdating) { pendingGalleryReveal = id }
            else { revealInGallery(id) }
        }
    }
    private func closeAllPreviews() {
        for doc in previewDocuments { doc.close() }
        previewDocuments = []; activeDocument = nil
    }
    private func revealInGallery(_ id: String) {
        guard let position = results.previewPositions[id] else { return }
        let page = results.previewOffsets[position] / Self.pageSize + 1
        if page * Self.pageSize > limit { limit = page * Self.pageSize }
        galleryAnchor = id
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
            reconcileFavoritePreviews()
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
        if removing { reconcileFavoritePreviews() }
        if job != nil { Self.libraryEdit.send(self) }
        if favoritesOnly { scheduleResults() }
    }
    private func reconcileFavoritePreviews() {
        for doc in previewDocuments where doc.cursor.favoritesOnly {
            var cursor = doc.cursor
            let current = cursor.offsets[cursor.position]
            cursor.offsets.removeAll { !favorites.contains(cursor.items[$0].id) }
            if cursor.offsets.isEmpty { closePreview(doc); continue }
            cursor.position = cursor.offsets.firstIndex { $0 >= current } ?? cursor.offsets.count - 1
            doc.cursor = cursor
        }
    }
    func match(for item: RecoveredMedia) -> FileComparison? { comparison?.record(for: item) }
    func tags(for item: RecoveredMedia) -> [String] {
        guard let record = visionLabels[item.id], record.applies(to: item) else { return [] }
        return record.tags
    }
    func refreshVisionLabels() {
        var loaded: [String: MediaLabels] = [:]
        if let job, let favoritesRoot {
            let prefix = "mediaLabels." + job.id + "/"
            for (key, value) in preferences.dictionaryRepresentation() where key.hasPrefix(prefix) {
                if let data = value as? Data, let record = try? JSONDecoder().decode(MediaLabels.self, from: data) {
                    loaded[favoritesRoot.appendingPathComponent(String(key.dropFirst(prefix.count))).path] = record
                }
            }
        }
        if loaded != visionLabels { visionLabels = loaded }
    }
    @discardableResult func saveVisionLabels(_ tags: [String], model: String, item: RecoveredMedia, jobID: String) -> Bool {
        guard job?.id == jobID, let root = favoritesRoot, item.isCurrentFile,
              item.id.hasPrefix(root.path + "/"), !tags.isEmpty else { return false }
        let record = MediaLabels(tags: tags, model: model, size: item.size, modified: item.modified.timeIntervalSince1970)
        guard let data = try? JSONEncoder().encode(record) else { return false }
        preferences.set(data, forKey: "mediaLabels." + jobID + "/" + String(item.id.dropFirst(root.path.count + 1)))
        visionLabels[item.id] = record
        Self.libraryEdit.send(self)
        return true
    }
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
    var canResume: Bool { job?.isCatalog == true && job?.canResume == true && !busy && state?.phase != .completed }
    var canStart: Bool { !demoMode && job == nil && !busy && !comparisonRunning && source != nil && (photos || videos) }

    // Directory enumeration reports physical paths, including /private/var on macOS.
    private static func indexedPath(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }

    init(preferences: UserDefaults = .standard, emptyWorkspace: Bool = false, initialResultsFolder: URL? = nil, initialMedia: URL? = nil) {
        self.preferences = preferences
        self.initialResultsFolder = initialResultsFolder
        recordDestination = preferences.string(forKey: "scanRecordDestination").map { URL(fileURLWithPath: $0, isDirectory: true) }
        if initialResultsFolder != nil { pendingPreviewPath = initialMedia.map(Self.indexedPath) }
        Self.libraryEdit.sink { [weak self] source in
            guard let self, self !== source, self.job?.id == source.job?.id else { return }
            self.refreshFavorites(); self.refreshVisionLabels()
        }.store(in: &galleryFeeds)
        if !emptyWorkspace { loadWorkspace() }
    }

    // Secondary galleries share the existing index and live scan updates. Each
    // has its own filters, scroll position and media windows.
    func makeGallery() -> AppModel? {
        guard let config = job else { return nil }
        let gallery = AppModel(preferences: preferences, emptyWorkspace: true)
        gallery.gallerySource = self
        gallery.browsedJobID = config.id
        gallery.job = config; gallery.section = .results
        func follow<Value>(_ stream: Published<Value>.Publisher, _ key: ReferenceWritableKeyPath<AppModel, Value>) {
            stream.sink { [weak self, weak gallery] value in
                if self?.job?.id == config.id { gallery?[keyPath: key] = value }
            }.store(in: &gallery.galleryFeeds)
        }
        follow($state, \.state); follow($index, \.index); follow($comparison, \.comparison)
        follow($photoCatalog, \.photoCatalog); follow($videoCatalog, \.videoCatalog)
        follow($language, \.language); follow($martianMode, \.martianMode)
        gallery.existingFilter = existingFilter; gallery.mediaFilter = mediaFilter
        gallery.hideThumbnails = hideThumbnails; gallery.search = search; gallery.selectedYear = selectedYear
        gallery.yearStart = yearStart; gallery.yearEnd = yearEnd; gallery.includeUnknownDates = includeUnknownDates
        gallery.oldestFirst = oldestFirst; gallery.favoritesOnly = favoritesOnly
        return gallery
    }

    private func loadWorkspace() {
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
        // Restoring an unplugged or permission-gated drive must not block the workspace at launch.
        let paths = preferences.stringArray(forKey: "recentJobs") ?? []
        let requested = initialResultsFolder
        let recordFolder = recordDestination
        loadingHistory = true
        Task {
            let (saved, preferred, explicit) = await Task.detached(priority: .userInitiated) {
                var roots = recordFolder.map { [$0] } ?? []
                if let support = try? JobFiles.supportURL(ownerUID: getuid()) { roots.append(support) }
                let history = Self.savedJobs(paths: paths, roots: roots)
                let preferred = requested == nil ? history.first(where: {
                    (try? JobFiles.read(RecoveryState.self, from: $0.stateURL).phase.active) == true && JobFiles.isRunning($0.jobURL)
                }) : nil
                let chosen = requested.map { url in Result { try Self.validatedJob(at: url) } }
                return (history, preferred, chosen)
            }.value
            if let workspace { workspace.restoreHistory(saved) } else { recentJobs = saved }
            defer {
                loadingHistory = false
                workspace?.restoreRunning()
                workspace?.adoptSavedCatalog()
            }
            guard canRestoreSelection, job == nil, !busy else { return }
            if let explicit {
                do { openInitialJob(try explicit.get()) }
                catch { self.error = error.localizedDescription }
            } else if let preferred { loadJob(preferred) }
        }
    }

    private func openInitialJob(_ config: RecoveryConfig) {
        // Another copy may be scanning here. Read its live state and
        // build any missing preview metadata in memory.
        browsedJobID = config.id
        remember(config)
        loadJob(config)
        mediaFilter = .all
        if let path = pendingPreviewPath, let root = favoritesRoot,
           path.hasPrefix(root.path + "/"), path.dropFirst(root.path.count + 1).split(separator: "/").first?.hasPrefix("recup_dir.") == true,
           let item = MediaIndex.recoveredFile(at: URL(fileURLWithPath: path)) {
            mediaFilter = item.kind
            openMedia(item)
            // Show the file immediately. Attach its neighbours when the album has finished indexing.
            pendingPreviewPath = item.id
            activeDocument?.revealOnClose = true
        }
    }

    func refreshDisks() { sourceRefresh &+= 1; workspace?.refreshDisks() }

    func applyDiskInventory(_ updated: [RecoveryDisk]) {
        if updated != disks { disks = updated }
        if job == nil, !busy, selectedDiskID != nil, selectedDisk == nil {
            selectedDiskID = nil
        }
        if job == nil && imageSource == nil && selectedDiskID == nil && !busy && section == .current {
            let mounted = updated.filter { $0.volumes.contains { $0.mountPoint != nil } }
            let preferred = preferences.string(forKey: "preferredSourceID")
            selectedDiskID = (mounted.first { $0.id == preferred } ?? mounted.first)?.id
        }
    }

    func chooseDisk(_ disk: RecoveryDisk) {
        guard let attached = disks.first(where: { $0.device == disk.device && $0.id == disk.id }) else { return }
        let choice = RecoverySource(disk: attached)
        if let workspace { workspace.choose(choice) }
        else { setDraftSource(choice) }
    }

    func setDraftSource(_ choice: RecoverySource) {
        guard !busy, job == nil else { return }
        selectedDiskID = choice.disk?.id
        imageSource = choice.isDevice ? nil : choice
        if let id = selectedDiskID { UserDefaults.standard.set(id, forKey: "preferredSourceID") }
    }

    func chooseImage(at url: URL) throws {
        let image = try RecoverySource.image(url)
        _ = try image.checkedImageURL()
        if let workspace { workspace.choose(image) }
        else { setDraftSource(image) }
    }

    func chooseRecordDestination(_ folder: URL?) throws {
        guard job == nil, !busy else { throw RecoveryError(t("tip_pause")) }
        let resolved = folder?.resolvingSymlinksInPath().standardizedFileURL
        if let resolved, let disk = selectedDisk { try DiskInventory.ensureDifferentDisk(source: disk, destination: resolved) }
        if let resolved, !FileManager.default.isWritableFile(atPath: resolved.path) { throw CocoaError(.fileWriteNoPermission) }
        if let workspace { workspace.setRecordDestination(resolved) }
        else { applyRecordDestination(resolved) }
    }

    func applyRecordDestination(_ folder: URL?) {
        recordDestination = folder
        preferences.set(folder?.path, forKey: "scanRecordDestination")
    }

    func start() {
        guard canStart, let source else { return }
        preparing = true
        let p = photos, v = videos, b = keepBroken, recordFolder = recordDestination
        Task {
            do {
                let config = try await Task.detached(priority: .userInitiated) {
                    let destination: URL
                    if let recordFolder { destination = recordFolder }
                    else {
                        destination = try JobFiles.supportURL(ownerUID: getuid())
                        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                                                                attributes: [.posixPermissions: 0o700])
                    }
                    return try JobFiles.prepare(source: source, destination: destination, photos: p, videos: v, keepBroken: b, catalog: true)
                }.value
                job = config
                state = try JobFiles.read(RecoveryState.self, from: config.stateURL)
                index = MediaIndex(items: [], bytes: 0)
                remember(config)
                if section == .scan || section == .current { section = .candidates }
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
        if config.isCatalog, section == .scan { section = .candidates }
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
        do {
            try process.run()
            if browsedJobID == config.id { browsedJobID = nil }
        }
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
        guard !busy, let job, job.isCatalog, !job.canResume, !JobFiles.isRunning(job.jobURL) else { return }
        let flag = job.jobURL.appendingPathComponent("暫停請求")
        do { if FileManager.default.fileExists(atPath: flag.path) { try FileManager.default.removeItem(at: flag) } }
        catch { self.error = error.localizedDescription; return }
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
        let mayRepair = job.id != browsedJobID
        Task {
            let (loaded, running) = await Task.detached(priority: .utility) {
                (try? JobFiles.scanState(job, repairLegacy: mayRepair), JobFiles.isRunning(job.jobURL))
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
            if job.isCatalog, wasActive, section == .scan,
               fresh.phase == .completed || (fresh.phase == .paused && fresh.found > 0) { section = .candidates }
            if wasActive && !fresh.phase.active { refreshIndex(force: true) }
            let interval: Double = lastIndexedFound != fresh.found ? 6 : 30
            if forceIndex || (busy && Date().timeIntervalSince(lastIndexed) > interval) { refreshIndex(force: forceIndex) }
        }
    }

    func recoveredFilesDidMove() {
        if let source = gallerySource, source.job?.id == job?.id { source.recoveredFilesDidMove(); return }
        if indexing { refreshAfterMove = true } else { refreshIndex(force: true) }
    }

    func refreshIndex(force: Bool = false) {
        guard job?.isCatalog != true else { return }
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
            if refreshAfterMove { refreshAfterMove = false; refreshIndex(force: true) }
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
        if !config.isCatalog { destination = config.jobURL.deletingLastPathComponent().deletingLastPathComponent() }
        let needsScan = RawDiskAccessDenied.matches(state?.message ?? "") || (!config.isCatalog && state?.phase.active == true)
        section = needsScan ? .scan : (config.isCatalog ? .candidates : .results)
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
        guard !demoMode, let config = job else { return }
        if config.isCatalog { poll(); return }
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

    nonisolated private static func validatedJob(at folder: URL) throws -> RecoveryConfig {
        let config = try JobFiles.read(RecoveryConfig.self, from: folder.appendingPathComponent("工作設定.json"))
        guard config.jobURL.standardizedFileURL == folder.standardizedFileURL else { throw RecoveryError("工作資料夾已搬移。繼續掃描需要原來的路徑；已有檔案可直接在 Finder 開啟。") }
        guard config.ownerUID == getuid() else { throw RecoveryError("這個工作由其他使用者建立。") }
        return config
    }

    nonisolated static func savedJobs(paths: [String], roots: [URL]) -> [RecoveryConfig] {
        var indicated = Set(paths.map { URL(fileURLWithPath: $0).deletingLastPathComponent().standardizedFileURL })
        let fm = FileManager.default
        let support = try? JobFiles.supportURL(ownerUID: getuid())
        for root in Set(roots.map { $0.resolvingSymlinksInPath().standardizedFileURL }) {
            let names = root.path == support?.path ? [JobFiles.scanRecordsFolder, "Catalogs"] : [JobFiles.scanRecordsFolder]
            for name in names {
                let parent = root.appendingPathComponent(name, isDirectory: true)
                let folders = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    indicated.insert(folder.standardizedFileURL)
                }
            }
        }
        return indicated.compactMap { try? validatedJob(at: $0) }.sorted { $0.createdAt > $1.createdAt }
    }
    func openExistingJob(at folder: URL) throws {
        let config = try Self.validatedJob(at: folder)
        remember(config)
        selectJob(config)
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

    var resultFolder: URL? { job?.isCatalog == true ? lastRestore?.destination : job?.jobURL }
    func openFolder() { if let resultFolder { NSWorkspace.shared.open(resultFolder) } }

    func restoreCandidates(_ selection: Set<String>, from jobID: String, to folder: URL) throws {
        guard let job, job.id == jobID, job.isCatalog, !busy, !selection.isEmpty else {
            throw RecoveryError(t("select_candidates"))
        }
        transferring = true
        Task {
            defer { transferring = false; refreshDisks() }
            do {
                let (report, _) = try await Self.transfer(CatalogTransfer(destination: folder, candidates: selection), job: job)
                if !report.recovered.isEmpty {
                    candidateSelection.subtract(report.recovered)
                    lastRestore = report
                    if let destination = report.destination {
                        self.destination = destination
                        preferences.set(destination.path, forKey: "destination")
                    }
                }
                if let message = report.error { error = message }
                if let remount = report.remount { state?.remountMessage = remount }
            } catch { self.error = error.localizedDescription }
        }
    }

    var candidateDisk: RecoveryDisk? {
        guard let source = job?.source, source.isDevice else { return nil }
        return disks.first { source.matches(RecoverySource(disk: $0)) }
    }

    var canPreviewCandidates: Bool {
        guard let job, job.isCatalog, !transferring, !preparing,
              job.source.disk == nil || candidateDisk != nil else { return false }
        switch state?.phase {
        case .authorizing, .preparing, .pausing: return false
        default: return true
        }
    }

    func readCandidate(_ item: RecoveryCandidate, in jobID: String) async throws -> CandidateContent {
        guard let job, job.id == jobID, canPreviewCandidates else { throw RecoveryError(t("preview_unavailable")) }
        let disk = candidateDisk
        let preview = try await CandidatePreviewAccess.shared.preview(item, config: job, disk: disk)
        try Task.checkCancellation()
        if candidatePreviewReady != jobID { candidatePreviewReady = jobID }
        return preview
    }

    private nonisolated static func transfer(_ request: CatalogTransfer, job: RecoveryConfig) async throws -> (CatalogReceipt, Data) {
        try await Task.detached(priority: .userInitiated) {
            let identifier = UUID()
            let requestURL = RecoveryCatalog.requestURL(identifier, in: job)
            let receiptURL = RecoveryCatalog.receiptURL(identifier, in: job)
            try JobFiles.write(request, to: requestURL)
            defer {
                try? FileManager.default.removeItem(at: requestURL)
                try? FileManager.default.removeItem(at: receiptURL)
            }
            let fallback = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("RecoveryWorker")
            let process = Process(), stdout = Pipe(), stderr = Pipe()
            process.executableURL = Bundle.main.url(forAuxiliaryExecutable: "RecoveryWorker") ?? fallback
            var arguments = ["--config", job.configURL.path, "--transfer", identifier.uuidString]
            let attachment = try job.source.disk.map { try DiskAttachment(DiskInventory.resolve($0)) }
            let channel = try attachment.map { _ in try DiskAccessChannel() }
            if let attachment { arguments += ["--disk-attachment", String(attachment.registryID)] }
            process.arguments = arguments
            process.standardInput = channel?.child ?? FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
            do { try process.run() }
            catch {
                try? channel?.child.close()
                try? channel?.parent.close()
                throw error
            }
            try? channel?.child.close()
            let authorization: Task<String?, Never>? = attachment.flatMap { disk in channel.map { socket in
                Task.detached(priority: .userInitiated) { DiskAccessSessions.shared.serve(socket.parent, attachment: disk) }
            } }
            let diagnostic: Task<Data, Never> = Task.detached { stderr.fileHandleForReading.readDataToEndOfFile() }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let accessError = await authorization?.value
            let output = String(decoding: await diagnostic.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard var report = try? JobFiles.read(CatalogReceipt.self, from: receiptURL) else {
                throw RecoveryError(accessError ?? output.nilIfEmpty ?? "未能開啟選取的候選檔案。")
            }
            if let accessError, report.error != nil { report.error = accessError }
            return (report, data)
        }.value
    }

    func pollComparison() {
        guard let job, !job.isCatalog, !comparisonReading, Date().timeIntervalSince(lastComparisonRead) >= 3 else { return }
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
        guard job?.isCatalog != true else { return }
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
        guard !demoMode, !loadingSavedCatalogs, !cataloging, !busy, !comparisonRunning, comparison?.phase == "complete", let job else { return }
        let signature = "\(job.id):\(mediaRevision):\(comparison?.updated ?? 0)"
        guard lastCatalogSignature != signature else { return }
        lastCatalogSignature = signature
        cataloging = true
        let cache = photoCatalog, id = job.id, destination = job.id == browsedJobID ? nil : job.jobURL
        let allItems = index.items, snapshot = comparison
        Task {
            let updated = await Task.detached(priority: .utility) {
                let items = allItems.filter { $0.kind == .photo && !$0.isThumbnail && snapshot?.record(for: $0)?.status != "existing" }
                return PhotoCatalog.build(items, job: destination, cached: cache)
            }.value
            if self.job?.id == id { photoCatalog = updated }
            cataloging = false
        }
    }
    func refreshVideoCatalog(forGallery: Bool = false) {
        guard forGallery || [.all, .video].contains(mediaFilter) else { return }
        if let source = gallerySource, source.job?.id == job?.id {
            source.refreshVideoCatalog(forGallery: true)
            return
        }
        guard !demoMode, !loadingSavedCatalogs, !videoCataloging, let job else { return }
        let signature = "\(job.id):\(mediaRevision)"
        guard lastVideoCatalogSignature != signature else { return }
        lastVideoCatalogSignature = signature
        videoCataloging = true
        let items = index.items, cache = videoCatalog, destination = job.id == browsedJobID ? nil : job.jobURL
        videoCatalogTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { await VideoCatalog.build(items, job: destination, cached: cache) }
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
        Self.saveJobPaths(recentJobs, to: preferences)
    }

    static func saveJobPaths(_ jobs: [RecoveryConfig], to defaults: UserDefaults = .standard) {
        let paths = jobs.map { $0.configURL.path }
        let known = Set(paths)
        defaults.set(paths + (defaults.stringArray(forKey: "recentJobs") ?? []).filter { !known.contains($0) }, forKey: "recentJobs")
    }

}
