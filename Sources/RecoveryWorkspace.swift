import Foundation
import Combine

/// Each source keeps its own model, workers, results and view filters.
@MainActor final class RecoveryWorkspace: ObservableObject {
    @Published private(set) var current: AppModel
    private var sessions: [AppModel]
    private let readDisks: @Sendable () throws -> [RecoveryDisk]
    private var diskObservation: AnyCancellable?
    private var diskRefresh: Task<Void, Never>?
    private var diskRefreshPending = false
    private var reportDiskErrors = false
    private weak var newJobDraft: AppModel?
    private var knownMounts = Set<String>()

    init(model: AppModel, diskChanges: AnyPublisher<Void, Never>? = nil,
         readDisks: @escaping @Sendable () throws -> [RecoveryDisk] = { try DiskMonitor.inventory() }) {
        current = model
        sessions = [model]
        self.readDisks = readDisks
        model.workspace = self
        restoreRunning()
        if !model.demoMode {
            diskObservation = (diskChanges ?? DiskMonitor.shared.changes).sink { [weak self] in
                self?.refreshDisks(showErrors: false)
            }
            refreshDisks()
        }
    }
    convenience init() { self.init(model: AppModel()) }

    func session(for source: RecoverySource) -> AppModel? {
        let matches = sessions.reversed().filter { ($0.job?.source ?? $0.source)?.matches(source) == true }
        return matches.first { $0.busy || $0.comparisonRunning } ?? matches.first { $0 === current } ?? matches.first
    }

    private func makeDraft() -> AppModel {
        let next = AppModel(emptyWorkspace: true)
        next.workspace = self
        next.disks = current.disks
        next.refreshing = current.refreshing
        next.recentJobs = current.recentJobs
        next.destination = current.destination
        sessions.append(next)
        return next
    }

    private func activate(_ next: AppModel, section: AppSection) {
        if current !== next {
            if next.language != current.language { next.language = current.language }
            if next.martianMode != current.martianMode { next.martianMode = current.martianMode }
            current = next
            next.activateJob()
        }
        next.section = section
    }

    func newScan() {
        current.choseWork()
        let draft = sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        draft.choseWork()
        newJobDraft = draft
        activate(draft, section: .scan)
    }

    func choose(_ source: RecoverySource) {
        current.choseWork()
        let section: AppSection = source.isDevice && current.section == .current ? .current : .scan
        let known = session(for: source)
        if let known, known.busy || known.comparisonRunning {
            activate(known, section: section)
            return
        }
        let explicitlyNew = newJobDraft === current && current.job == nil
        if !explicitlyNew {
            if let known, let job = known.job, job.isCatalog, FileManager.default.fileExists(atPath: job.configURL.path) {
                activate(known, section: section)
                return
            }
            if let saved = savedCatalog(for: source) {
                show(saved, section: section)
                return
            }
        }
        let draft = explicitlyNew && current.job == nil ? current :
            (known?.job == nil ? known : nil) ?? sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        draft.choseWork()
        draft.setDraftSource(source)
        activate(draft, section: section)
    }

    func show(_ config: RecoveryConfig, section: AppSection = .results) {
        current.choseWork()
        let section: AppSection = section == .results && config.isCatalog ? .candidates : section
        if let known = sessions.first(where: { $0.job?.id == config.id }) {
            activate(known, section: section)
            return
        }
        let next = sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        next.loadJob(config)
        activate(next, section: section)
    }

    private func savedCatalog(for source: RecoverySource) -> RecoveryConfig? {
        current.recentJobs.first {
            $0.isCatalog && $0.source.matches(source) && FileManager.default.fileExists(atPath: $0.configURL.path)
        }
    }

    func adoptSavedCatalog() {
        guard current.canRestoreSelection, !current.loadingHistory, current.job == nil, current.section == .current,
              let disk = current.selectedDisk, let config = savedCatalog(for: RecoverySource(disk: disk)) else { return }
        show(config, section: .current)
    }

    func setRecordDestination(_ folder: URL?) {
        for session in sessions { session.applyRecordDestination(folder) }
    }

    func updateDisks(_ disks: [RecoveryDisk]) {
        for session in sessions { session.applyDiskInventory(disks) }
    }

    func refreshDisks(showErrors: Bool = true) {
        guard !current.demoMode else { return }
        diskRefreshPending = true
        reportDiskErrors = reportDiskErrors || showErrors
        guard diskRefresh == nil else { return }
        for session in sessions { session.refreshing = true }
        diskRefresh = Task { [weak self] in await self?.reloadDisks() }
    }

    func waitForDiskRefresh() async {
        if let diskRefresh { await diskRefresh.value }
    }

    private func reloadDisks() async {
        repeat {
            diskRefreshPending = false
            let read = readDisks
            let result = await Task.detached(priority: .utility) {
                // An attach/eject can land between two diskutil calls.
                do { return Result<[RecoveryDisk], Error>.success(try read()) }
                catch {
                    try? await Task.sleep(for: .milliseconds(450))
                    return Result { try read() }
                }
            }.value
            // A notification during enumeration may have invalidated this snapshot.
            guard !diskRefreshPending else { continue }
            switch result {
            case .success(let disks):
                updateDisks(disks)
                adoptSavedCatalog()
                discoverAttachedHistory(disks)
            case .failure(let error):
                if reportDiskErrors { current.error = error.localizedDescription }
            }
            reportDiskErrors = false
        } while diskRefreshPending
        diskRefresh = nil
        for session in sessions { session.refreshing = false }
    }

    func remember(_ config: RecoveryConfig) {
        var recent = current.recentJobs.filter { $0.id != config.id }
        recent.insert(config, at: 0)
        for session in sessions { session.recentJobs = recent }
        AppModel.saveJobPaths(recent)
    }

    func poll() {
        current.poll()
        for session in sessions where session !== current && (session.busy || session.comparisonRunning) {
            session.poll(background: true)
        }
    }

    func restoreHistory(_ saved: [RecoveryConfig]) {
        var known = Set(current.recentJobs.map(\.id))
        let merged = (current.recentJobs + saved.filter { known.insert($0.id).inserted }).sorted { $0.createdAt > $1.createdAt }
        if merged.map(\.jobPath) == current.recentJobs.map(\.jobPath) { return }
        for session in sessions { session.recentJobs = merged }
    }

    private func discoverAttachedHistory(_ disks: [RecoveryDisk]) {
        let mounts = Set(disks.flatMap(\.volumes).compactMap(\.mountPoint))
        let newMounts = mounts.subtracting(knownMounts)
        knownMounts = mounts
        guard !newMounts.isEmpty else { return }
        let roots = newMounts.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let paths = (UserDefaults.standard.stringArray(forKey: "recentJobs") ?? []).filter { path in
            newMounts.contains { path.hasPrefix($0 + "/") }
        }
        Task {
            let saved = await Task.detached(priority: .utility) { AppModel.savedJobs(paths: paths, roots: roots) }.value
            guard !saved.isEmpty else { return }
            restoreHistory(saved)
            adoptSavedCatalog()
            restoreRunning()
        }
    }

    func restoreRunning() {
        let remaining = current.recentJobs.filter { $0.id != current.job?.id }
        guard !remaining.isEmpty, !current.demoMode else { return }
        Task {
            let active = await Task.detached(priority: .utility) {
                remaining.compactMap { config -> (RecoveryConfig, Bool)? in
                    let comparing = ComparisonFiles.running(config.jobURL)
                    return comparing || JobFiles.isRunning(config.jobURL) ? (config, comparing) : nil
                }
            }.value
            for (config, comparing) in active where !sessions.contains(where: { $0.job?.id == config.id }) {
                let session = makeDraft()
                session.loadJob(config, background: true)
                session.comparisonRunning = comparing
            }
            if !active.isEmpty { objectWillChange.send() }
        }
    }
}
