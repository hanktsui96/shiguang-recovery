// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor private final class DuplicateSession: ObservableObject {
    let job: RecoveryConfig
    @Published private(set) var report: DuplicateReport?
    @Published private(set) var staged = [String]()
    @Published private(set) var phase = ""
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var working = false
    @Published private(set) var scanning = false
    @Published var error: String?
    private var fullReport: DuplicateReport?
    private var task: Task<Void, Never>?, token: UUID?
    init(_ job: RecoveryConfig) { self.job = job }
    private func showError(_ value: Error) {
        if !(value is CancellationError) { error = (value as? DuplicateError)?.rawValue ?? value.localizedDescription }
    }
    func loadStaged() async {
        let job = self.job
        do { staged = try await Task.detached(priority: .utility) { try DuplicateStore(job).staged() }.value } catch {
            showError(error)
        }
    }
    func scan() {
        guard !working else { return }
        working = true
        scanning = true
        error = nil
        report = nil
        fullReport = nil
        phase = "dupe_hash"
        done = 0
        total = 0
        let id = UUID()
        let job = self.job
        token = id
        task = Task.detached(priority: .utility) { [weak self] in
            do {
                var last = 0.0
                var previous = ""
                let report = try DuplicateAnalysis.scan(job) { stage, done, total in
                    let time = ProcessInfo.processInfo.systemUptime
                    guard stage != previous || time - last > 0.20 else { return }
                    previous = stage
                    last = time
                    Task { @MainActor [weak self] in
                        guard let self, self.token == id else { return }
                        self.phase = stage
                        self.done = done
                        self.total = total
                    }
                }
                await self?.finished(id, result: .success(report))
            } catch { await self?.finished(id, result: .failure(error)) }
        }
    }
    private func finished(_ id: UUID, result: Result<DuplicateReport, Error>) {
        guard id == token else { return }
        token = nil
        working = false
        scanning = false
        task = nil
        phase = ""
        switch result {
        case .success(let value):
            fullReport = value; applyShelf()
        case .failure(let error): showError(error)
        }
    }
    private func applyShelf() {
        guard var visible = fullReport else { return }
        let moved = Set(staged)
        if !moved.isEmpty {
            for i in visible.groups.indices { visible.groups[i].files.removeAll { moved.contains($0.relative) } }
            visible.groups.removeAll { $0.files.count < 2 }
        }
        report = visible
    }
    func cancelScan() { if scanning { task?.cancel() } }
    func change(model: AppModel, action: @escaping (DuplicateStore) throws -> Void) {
        guard !working, !model.busy, !model.comparisonRunning, model.job?.id == job.id else { return }
        let job = self.job
        error = nil
        working = true
        phase = "dupe_check_files"
        done = 0
        total = 0
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    let store = try DuplicateStore(job)
                    try action(store)
                }.value
            } catch { showError(error) }
            // A partially completed batch is fully represented by its mirrored staged paths.
            await loadStaged()
            applyShelf()
            if model.job?.id == job.id { model.recoveredFilesDidMove() }
            phase = ""
            working = false
        }
    }
}

private final class DuplicateSelection: ObservableObject {
    @Published var shelf = false
    @Published var selected: String?
    @Published var keep = ""
    @Published var marked = Set<String>()
    @Published var reviewed = false
    @Published var confirming = false
    @Published var filter: DuplicateKind?
}

struct DuplicatePanel: View {
    @ObservedObject var model: AppModel
    @StateObject private var session: DuplicateSession
    @StateObject private var choice = DuplicateSelection()
    private let windowID: String
    private static func id(_ job: RecoveryConfig) -> String { "duplicates-" + job.id }
    @MainActor static func open(_ model: AppModel) {
        guard let job = model.job else { return }
        let key = id(job)
        XPUtilityWindow.open(
            key, model: model, titleKey: "dupe_title", icon: "square.on.square", size: NSSize(width: 930, height: 590),
            minimum: NSSize(width: 650, height: 420)
        ) {
            DuplicatePanel(model: model, job: job, windowID: key)
        }
    }
    private init(model: AppModel, job: RecoveryConfig, windowID: String) {
        self.model = model
        self.windowID = windowID
        _session = StateObject(wrappedValue: DuplicateSession(job))
    }
    private var groups: [DuplicateGroup] { session.report?.groups ?? [] }
    private var displayed: [DuplicateGroup] { choice.filter.map { f in groups.filter { $0.kind == f } } ?? groups }
    private var group: DuplicateGroup? { groups.first { $0.id == choice.selected } }
    private var canWrite: Bool {
        !model.busy && !model.comparisonRunning && model.job?.id == session.job.id && !session.working
    }
    private func select(_ g: DuplicateGroup?) {
        choice.selected = g?.id
        choice.keep = g?.recommended?.id ?? ""
        if let g, g.kind == .exact, !choice.keep.isEmpty {
            choice.marked = Set(g.files.map(\.id)).subtracting([choice.keep])
        } else {
            choice.marked = []
        }
        choice.reviewed = false
        choice.confirming = false
    }
    private func headerButton(_ key: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(model.t(key), systemImage: icon) }.buttonStyle(XPButtonStyle())
            .accessibilityIdentifier(key)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if session.scanning {
                    headerButton("cancel", "stop.fill") { session.cancelScan() }
                } else {
                    headerButton("dupe_scan", "magnifyingglass") {
                        choice.shelf = false
                        select(nil)
                        session.scan()
                    }.disabled(session.working)
                }
                headerButton("dupe_shelf", "tray.full") {
                    choice.shelf.toggle()
                    choice.confirming = false
                }
                if !session.staged.isEmpty { Text("\(session.staged.count)").monospacedDigit() }
                Spacer()
                Text(session.job.jobURL.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }.padding(8).classicToolbar()
            if let error = session.error {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(model.t(error)).textSelection(.enabled)
                    Spacer()
                    Button {
                        session.error = nil
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.plain)
                }.padding(7).background(Color.yellow.opacity(0.22))
            }
            if choice.shelf {
                shelfView
            } else if choice.confirming, let group {
                confirmView(group)
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        ClassicMenu(title: model.t(choice.filter?.rawValue ?? "all")) {
                            HStack {
                                Text(model.t(choice.filter?.rawValue ?? "all"))
                                Spacer()
                                Image(systemName: "chevron.down")
                            }
                            .padding(.horizontal, 7).frame(height: 23).classicToolbar()
                        } items: {
                            Button(model.t("all")) {
                                choice.filter = nil
                                select(nil)
                            }
                            ForEach(DuplicateKind.allCases, id: \.self) { kind in
                                Button(model.t(kind.rawValue)) {
                                    choice.filter = kind
                                    select(nil)
                                }
                            }
                        }.padding(6)
                        Divider()
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(displayed) { g in
                                    Button {
                                        select(g)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(g.files[0].media.name).lineLimit(1).truncationMode(.middle)
                                            Text(model.t(g.kind.rawValue) + " · \(g.files.count)").font(.caption)
                                        }.frame(maxWidth: .infinity, alignment: .leading).padding(7)
                                            .background(choice.selected == g.id ? xpBlue.opacity(0.18) : Color.clear)
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("duplicate-group-" + g.kind.rawValue)
                                }
                            }
                        }
                    }.frame(width: 206).background(Color.white.opacity(0.62))
                    Divider()
                    if let group {
                        detail(group)
                    } else {
                        empty(
                            session.report == nil ? "dupe_ready" : displayed.isEmpty ? "dupe_none" : "dupe_select",
                            icon: "square.on.square")
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                if session.working {
                    if session.total > 0 {
                        ProgressView(value: Double(session.done), total: Double(session.total)).frame(width: 100)
                    } else {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 18, height: 18)
                    }
                    Text(model.t(session.phase))
                    if session.total > 0 { Text("\(session.done) / \(session.total)").monospacedDigit() }
                } else if let result = session.report {
                    Text(model.t("dupe_groups") + " \(groups.count)")
                    Divider().frame(height: 15)
                    Text(model.t("files") + " \(result.total)")
                    if result.visualUnavailable + result.skipped > 0 {
                        Text(model.t("dupe_skipped") + " \(result.visualUnavailable + result.skipped)").help(
                            model.t("dupe_skipped_help"))
                    }
                }
                Spacer()
                if DuplicateProbe.ffprobe == nil { Text(model.t("dupe_ffmpeg")).font(.caption) }
            }.padding(.horizontal, 8).frame(height: 27)
        }.background(xpCream).foregroundStyle(xpInk).font(.custom(model.language.fontName, size: 13))
            .task { await session.loadStaged() }
            .onDisappear { session.cancelScan() }
            .onChange(of: model.job?.id) { _, id in if id != session.job.id { XPUtilityWindow.close(windowID) } }
            .onChange(of: session.working) { old, new in
                if old && !new, !choice.shelf { if let group { select(group) } else { select(displayed.first) } }
            }
    }
    private func empty(_ key: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(xpBlue)
            Text(model.t(key))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
    }
    private func fileDetails(_ f: DuplicateFile, group: DuplicateGroup) -> String {
        let size = f.width > 0 && f.height > 0 ? "\(f.width) × \(f.height)" : "—"
        let quality = !f.verified ? "dupe_unverified" : group.recommended?.id == f.id ? "dupe_recommended" : "dupe_verified"
        return [size, formattedBytes(f.media.size), model.t(quality)].joined(separator: " · ")
    }
    private func detail(_ g: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.t(g.kind.rawValue)).font(.headline)
            Text(g.evidence.sorted().map { model.t($0) }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(g.files) { f in
                        HStack(spacing: 8) {
                            Button {
                                choice.keep = f.id
                                choice.marked.remove(f.id)
                                if g.kind == .exact { choice.marked = Set(g.files.map(\.id)).subtracting([choice.keep]) }
                                choice.reviewed = false
                            } label: {
                                Image(systemName: choice.keep == f.id ? "largecircle.fill.circle" : "circle")
                            }
                            .buttonStyle(.plain).disabled(!f.verified || session.working).help(model.t("dupe_keep"))
                            .accessibilityLabel(model.t("dupe_keep") + " " + f.media.name).accessibilityIdentifier(
                                "duplicate-keep-" + f.media.name)
                            Button {
                                _ = model.openMedia(f.media, newWindow: true)
                            } label: {
                                DuplicateThumbnail(file: f.media)
                            }
                            .buttonStyle(.plain).help(model.t("dupe_preview")).accessibilityLabel(
                                model.t("dupe_preview") + " " + f.media.name
                            )
                            .accessibilityIdentifier("duplicate-preview-" + f.media.name)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.media.name).lineLimit(1).truncationMode(.middle)
                                Text(fileDetails(f, group: g))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let evidence = g.memberEvidence[f.id] {
                                    Text(evidence.sorted().map { model.t($0) }.joined(separator: " · ")).font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text((f.relative as NSString).deletingLastPathComponent).font(.caption2).foregroundStyle(
                                    .secondary
                                ).lineLimit(1)
                            }
                            Spacer()
                            Toggle(
                                model.t("dupe_stage"),
                                isOn: Binding(
                                    get: { choice.marked.contains(f.id) },
                                    set: { value in
                                        if value { choice.marked.insert(f.id) } else { choice.marked.remove(f.id) }
                                        choice.reviewed = false
                                    })
                            ).toggleStyle(XPCheckStyle()).disabled(
                                choice.keep == f.id || choice.keep.isEmpty || session.working
                            )
                            .accessibilityIdentifier("duplicate-mark-" + f.media.name)
                        }.padding(.vertical, 5)
                        Divider()
                    }
                }
            }
            if g.recommended == nil { Text(model.t("dupe_no_keeper")).font(.caption) }
            if g.kind != .exact {
                Toggle(model.t("dupe_review_first"), isOn: $choice.reviewed).toggleStyle(XPCheckStyle())
                    .disabled(choice.marked.isEmpty).accessibilityIdentifier("duplicate-reviewed")
            }
            HStack {
                Spacer()
                headerButton("dupe_stage_selected", "tray.and.arrow.down") { choice.confirming = true }
                    .disabled(
                        !canWrite || choice.marked.isEmpty || choice.keep.isEmpty || (g.kind != .exact && !choice.reviewed))
            }
        }.padding(12).background(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func confirmView(_ g: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(model.t("dupe_confirm"), systemImage: "tray.and.arrow.down").font(.headline)
            Text(model.t("dupe_keep") + "  " + choice.keep).lineLimit(2)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading) { ForEach(choice.marked.sorted(), id: \.self) { Text($0) } }.frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            Text(model.t("dupe_shelf_help")).font(.caption)
            HStack {
                Spacer()
                headerButton("cancel", "xmark") { choice.confirming = false }
                headerButton("dupe_confirm_move", "checkmark") {
                    let keeper = choice.keep
                    let moving = choice.marked
                    let approved = choice.reviewed
                    choice.confirming = false
                    session.change(model: model) { try $0.stage(g, keep: keeper, move: moving, reviewed: approved) }
                }.disabled(!canWrite)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
    }
    @ViewBuilder private var shelfView: some View {
        if session.staged.isEmpty {
            empty("dupe_empty_shelf", icon: "tray")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(session.staged, id: \.self) { rel in
                        HStack {
                            Text(rel).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            headerButton("dupe_restore", "arrow.uturn.backward") {
                                session.change(model: model) { try $0.restore([rel]) }
                            }
                            .disabled(!canWrite)
                        }.padding(7)
                        Divider()
                    }
                }.padding(6)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
        }
    }
}

private struct DuplicateThumbnail: View {
    let file: RecoveredMedia
    @StateObject private var preview = TilePreview()

    var body: some View {
        ZStack {
            Color.white
            if let image = preview.thumbnail {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: file.isVideoFile ? "film" : "photo").foregroundStyle(xpBlue)
            }
        }
        .frame(width: 72, height: 50)
        .overlay(Rectangle().stroke(xpInk.opacity(0.3)))
        .task(id: file) { await preview.load(file) }
    }
}
