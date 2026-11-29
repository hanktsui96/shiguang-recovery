import Foundation
import Combine

/// Each source keeps its own model, workers, results and view filters.
@MainActor final class RecoveryWorkspace: ObservableObject {
    @Published private(set) var current: AppModel
    private var sessions: [AppModel]

    init(model: AppModel) {
        current = model
        sessions = [model]
        model.workspace = self
        if model.workspaceLoaded { restoreRunning() }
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
        let draft = sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        activate(draft, section: .scan)
    }

    func choose(_ source: RecoverySource) {
        if let known = session(for: source), known.busy || known.comparisonRunning || known.state?.phase != .completed {
            activate(known, section: .scan)
            return
        }
        if let saved = current.recentJobs.first(where: { $0.source.matches(source) && ($0.canResume || JobFiles.isRunning($0.jobURL)) }) {
            show(saved, section: .scan)
            return
        }
        let draft = sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        draft.setDraftSource(source)
        activate(draft, section: .scan)
    }

    func show(_ config: RecoveryConfig, section: AppSection = .results) {
        if let known = sessions.first(where: { $0.job?.id == config.id }) {
            activate(known, section: section)
            return
        }
        let next = sessions.first { $0.job == nil && $0.source == nil && !$0.busy } ?? makeDraft()
        next.loadJob(config)
        activate(next, section: section)
    }

    func updateDisks(_ disks: [RecoveryDisk]) {
        for session in sessions {
            session.disks = disks
            if session.job == nil, !session.preparing, !disks.contains(where: { $0.id == session.selectedDiskID }) {
                session.selectedDiskID = nil
            }
        }
    }

    func remember(_ config: RecoveryConfig) {
        var recent = current.recentJobs.filter { $0.id != config.id }
        recent.insert(config, at: 0)
        // Keep every live session reachable, even when the history list grows.
        let retained = recent.enumerated().filter { index, entry in
            index < 40 || sessions.contains { $0.job?.id == entry.id && ($0.busy || $0.comparisonRunning) }
        }.map(\.element)
        for session in sessions { session.recentJobs = retained }
        UserDefaults.standard.set(retained.map { $0.configURL.path }, forKey: "recentJobs")
    }

    func poll() {
        current.poll()
        for session in sessions where session !== current && (session.busy || session.comparisonRunning) {
            session.poll(background: true)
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
