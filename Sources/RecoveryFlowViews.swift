// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import AVFoundation
import SwiftUI

// Use the property wrapper when building with the standalone command-line tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

private struct MediaSelector: View {
    @EnvironmentObject var model: AppModel
    @Binding var kind: MediaKind
    var body: some View {
        HStack(spacing: 4) {
            ForEach([MediaKind.all, .photo, .video], id: \.self) { value in
                Button { kind = value } label: {
                    Label(model.t(value == .all ? "all" : value == .photo ? "photo" : "video"),
                          systemImage: value == .all ? "square.grid.2x2" : value == .photo ? "photo" : "film")
                }.buttonStyle(XPButtonStyle(selected: value == kind))
            }
        }
    }
}

struct SourceMediaView: View {
    private struct Input: Hashable {
        var disk: RecoveryDisk?
        var diskID: String?
        var recordPath: String?
        var revision: Int
        var scanning: Bool
    }
    @EnvironmentObject var model: AppModel
    @ViewState private var files: [RecoveredMedia] = []
    @ViewState private var kind: MediaKind = .all
    @ViewState private var search = ""
    @ViewState private var limit = 120
    @ViewState private var loading = false
    @ViewState private var readIssue = false
    @ViewState private var inventoryDiskID: String?

    private var input: Input {
        let sameSource = model.job?.source.disk?.id == model.selectedDiskID
        return Input(disk: model.selectedDisk, diskID: model.selectedDiskID,
                     recordPath: sameSource ? model.job?.jobPath : nil, revision: model.sourceRefresh,
                     scanning: sameSource && model.state?.phase.active == true)
    }
    private var filteredFiles: LazyFilterSequence<[RecoveredMedia]> {
        let inventory = inventoryDiskID == model.selectedDiskID ? files : []
        return inventory.lazy.filter { (kind == .all || $0.kind == kind) && (search.isEmpty || $0.name.localizedStandardContains(search)) }
    }
    private var hasMount: Bool { input.disk?.volumes.contains { $0.mountPoint != nil } == true }
    private var canOpen: Bool { hasMount }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(model.disks, id: \.device) { disk in
                        Button { model.chooseDisk(disk) } label: {
                            if disk.id == model.selectedDiskID { Label(disk.name, systemImage: "checkmark") }
                            else { Text(disk.name) }
                        }
                    }
                } label: {
                    Label(model.selectedDisk?.name ?? model.t("source"), systemImage: "externaldrive")
                        .lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: 260).disabled(model.disks.isEmpty)
                    .accessibilityIdentifier("current-media-drive")
                MediaSelector(kind: $kind)
                Spacer()
                TextField(model.t("search"), text: $search).frame(maxWidth: 170)
                Button { model.section = .scan } label: { Label(model.t("scan"), systemImage: "magnifyingglass") }
                    .buttonStyle(XPButtonStyle()).help(model.t("tip_start_catalog"))
                    .accessibilityIdentifier("current-media-scan")
            }.padding(10).background(xpCream)
            Divider()
            let visible = Array(filteredFiles.prefix(limit))
            if visible.isEmpty {
                VStack {
                    Spacer()
                    if loading || model.refreshing { ProgressView().controlSize(.small) }
                    else if input.scanning {
                        Label(model.t("current_media_unmounted"), systemImage: "externaldrive.badge.minus")
                            .foregroundStyle(.secondary)
                    }
                    else { Label(model.t(hasMount ? "no_current_media" : "no_mounted_media"), systemImage: "photo.on.rectangle") }
                    Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 134), spacing: 12)], spacing: 12) {
                        ForEach(visible) { item in
                            CurrentMediaTile(item: item, canOpen: canOpen) {
                                model.openMedia(item, from: Array(filteredFiles))
                            }
                                .onAppear { if visible.count == limit && item.id == visible.last?.id { limit += 120 } }
                        }
                    }.padding(14)
                }
            }
            HStack {
                Text(files.count.formatted()).monospacedDigit().accessibilityIdentifier("current-media-count")
                if loading { ProgressView().controlSize(.small) }
                if input.scanning && !visible.isEmpty {
                    Button { model.section = .candidates } label: {
                        Label(model.t("recoverable_media"), systemImage: "arrow.down.to.line")
                    }.buttonStyle(XPButtonStyle())
                }
                if readIssue {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(xpGold)
                        .help(model.t("current_media_partial")).accessibilityLabel(model.t("current_media_partial"))
                }
                Spacer()
                Image(systemName: "lock.shield").help(model.t("read_only"))
            }.font(.caption).padding(.horizontal, 10).padding(.vertical, 4).background(xpCream)
        }
        .task(id: input) { await load(input) }
        .onChange(of: kind) { _, _ in limit = 120 }
        .onChange(of: search) { _, _ in limit = 120 }
    }

    @MainActor private func load(_ input: Input) async {
        if inventoryDiskID != input.diskID {
            inventoryDiskID = input.diskID
            files = model.sourceMediaSnapshot?.diskID == inventoryDiskID ? model.sourceMediaSnapshot?.items ?? [] : []
            limit = 120
        }
        readIssue = false
        guard let disk = input.disk, hasMount else {
            if files.isEmpty, let diskID = input.diskID, let job = model.job, job.isCatalog, job.jobPath == input.recordPath {
                loading = true
                let saved = await Task.detached(priority: .utility) { try? RecoveryCatalog.readOriginalMedia(job, diskID: diskID) }.value
                guard !Task.isCancelled, input == self.input else { return }
                if let saved { files = saved.items; readIssue = saved.incomplete }
            }
            loading = false
            return
        }
        loading = true
        var receivedBatch = false
        enum Batch { case media([RecoveredMedia]), finished(Int) }
        let stream = AsyncThrowingStream<Batch, Error> { output in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var buffer: [RecoveredMedia] = []
                    var batchSize = 16
                    let errors = try MountedMediaInventory.visit(disk) {
                        buffer.append($0)
                        if buffer.count == batchSize {
                            output.yield(.media(buffer))
                            buffer.removeAll(keepingCapacity: true)
                            batchSize = 768
                        }
                    }
                    if !buffer.isEmpty { output.yield(.media(buffer)) }
                    output.yield(.finished(errors))
                    output.finish()
                } catch { output.finish(throwing: error) }
            }
            output.onTermination = { _ in task.cancel() }
        }
        do {
            for try await batch in stream {
                guard !Task.isCancelled, input == self.input else { return }
                switch batch {
                case .media(let batch):
                    if !receivedBatch { files = batch; receivedBatch = true }
                    else { files.append(contentsOf: batch) }
                case .finished(let errors):
                    if !receivedBatch { files = [] }
                    readIssue = errors > 0
                    model.sourceMediaSnapshot = (disk.id, files)
                }
            }
        } catch {
            guard !Task.isCancelled, input == self.input else { return }
            readIssue = true
        }
        if !Task.isCancelled, input == self.input { loading = false }
    }
}

private struct CurrentMediaTile: View {
    @StateObject private var preview = TilePreview()
    let item: RecoveredMedia
    let canOpen: Bool
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(spacing: 5) {
                ZStack {
                    Rectangle().fill(Color(red: 0.94, green: 0.95, blue: 0.96))
                    if let image = preview.thumbnail { Image(nsImage: image).resizable().scaledToFit().clipped() }
                    else { ClassicIcon(kind: item.isVideoFile ? .film : .photo, size: 38) }
                }.aspectRatio(4/3, contentMode: .fit).clipped().border(xpEdge.opacity(0.7))
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
        }.buttonStyle(.plain).disabled(!canOpen).help(item.url.path).accessibilityLabel(item.name)
            .accessibilityIdentifier("current-media-item")
            .task(id: canOpen ? item : nil) { await preview.load(item, cachedOnly: !canOpen) }
            .onDisappear { preview.clear() }
    }
}

struct CandidateRecoveryView: View {
    private struct Input: Hashable {
        var path: String?
        var active: Bool
        var attachment: [DiskVolume]
    }
    @EnvironmentObject var model: AppModel
    @ViewState private var candidates: [RecoveryCandidate] = []
    @ViewState private var existing = Set<String>()
    @ViewState private var loading = false
    @ViewState private var comparing = false
    @ViewState private var comparisonIssue = false
    @ViewState private var showExisting = false
    @ViewState private var kind: MediaKind = .all
    @ViewState private var search = ""
    @ViewState private var limit = 150
    @ViewState private var loadError: String?
    @ViewState private var loadedPath: String?
    @ViewState private var journalCursor: RecoveryCatalog.JournalCursor?
    @ViewState private var candidatePositions: [String: Int] = [:]
    @AppStorage("candidateGalleryShowsThumbnails") private var showsThumbnails = true

    private var input: Input {
        let mounts = model.disks.first { $0.id == model.job?.source.disk?.id }?.volumes ?? []
        let active = model.state?.phase.active == true
        return Input(path: model.job?.jobPath, active: active, attachment: active ? [] : mounts)
    }
    private var filteredCandidates: LazyFilterSequence<[RecoveryCandidate]> {
        candidates.lazy.filter { item in
            (showExisting || !existing.contains(item.id)) && (kind == .all || item.kind == kind) &&
                (search.isEmpty || item.name.localizedStandardContains(search) ||
                    item.date.map { String(Calendar.current.component(.year, from: $0)).contains(search) } == true)
        }
    }
    private var canRestore: Bool { !model.busy && !loading && !comparing && loadError == nil }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                MediaSelector(kind: $kind)
                Toggle(isOn: $showExisting) {
                    Label(model.t("show_existing_candidates"), systemImage: "checkmark.seal")
                }.toggleStyle(XPCheckStyle()).help(model.t("tip_catalog_compare"))
                Spacer()
                HStack(spacing: 4) {
                    layoutButton(true, key: "candidate_thumbnails", icon: "square.grid.2x2")
                    layoutButton(false, key: "candidate_list", icon: "list.bullet")
                }
                TextField(model.t("search"), text: $search).frame(maxWidth: 170)
            }.padding(10).background(xpCream)
            Divider()
            let visible = Array(filteredCandidates.prefix(limit))
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    else if let loadError { Label(loadError, systemImage: "exclamationmark.triangle") }
                    else if model.state?.phase.active == true { Label(model.t("scanning"), systemImage: "magnifyingglass") }
                    else { Label(model.t("no_candidates"), systemImage: "arrow.down.to.line") }
                    Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    candidateLayout(visible)
                }
            }
            Divider()
            HStack(spacing: 10) {
                Label(candidates.count.formatted(), systemImage: "doc")
                    .monospacedDigit().accessibilityIdentifier("catalog-candidate-count")
                Label(model.candidateSelection.count.formatted(), systemImage: "checkmark.circle")
                    .monospacedDigit().help(model.t("select_candidates"))
                if comparing {
                    ProgressView().controlSize(.small).help(model.t("catalog_comparing"))
                } else if comparisonIssue {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(xpGold).help(model.t("catalog_compare_unavailable"))
                }
                Spacer()
                if let restored = model.lastRestore, let folder = restored.destination {
                    Button { model.openFolder() } label: {
                        Label(restored.recovered.count.formatted(), systemImage: "folder")
                    }.buttonStyle(XPButtonStyle()).help(folder.path)
                }
                if model.transferring { ProgressView().controlSize(.small) }
                Button { XPFilePicker.open(.recover, model: model) } label: {
                    Label(model.t("recover_to"), systemImage: "arrow.down.to.line")
                }.buttonStyle(XPButtonStyle()).disabled(!canRestore || model.candidateSelection.isEmpty)
                    .accessibilityIdentifier("catalog-recover-to")
            }.padding(10).background(xpCream)
        }
        .task(id: input) { await load(input) }
        .onChange(of: kind) { _, _ in limit = 150 }
        .onChange(of: search) { _, _ in limit = 150 }
        .onChange(of: showExisting) { _, value in
            limit = 150
            if !value { model.candidateSelection.subtract(existing) }
        }
    }

    private func layoutButton(_ thumbnails: Bool, key: String, icon: String) -> some View {
        Button { showsThumbnails = thumbnails } label: { Image(systemName: icon).frame(width: 18) }
            .buttonStyle(XPButtonStyle(selected: showsThumbnails == thumbnails))
            .help(model.t(key)).accessibilityLabel(model.t(key))
            .accessibilityAddTraits(showsThumbnails == thumbnails ? .isSelected : [])
            .accessibilityIdentifier(thumbnails ? "candidate-grid-mode" : "candidate-list-mode")
    }

    @ViewBuilder private func candidateLayout(_ items: [RecoveryCandidate]) -> some View {
        if showsThumbnails, let config = model.job {
            let disk = model.candidateDisk, ready = model.candidatePreviewReady == config.id
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 134), spacing: 12)], spacing: 12) {
                ForEach(items) { item in
                    VStack(spacing: 4) {
                        Button { openCandidate(item) } label: {
                            CandidateThumbnail(item: item, config: config, disk: disk, enabled: model.canPreviewCandidates, accessReady: ready)
                        }.buttonStyle(.plain).disabled(!model.canPreviewCandidates || !item.canOpenPreview)
                            .help(model.t("preview")).accessibilityLabel(item.name).accessibilityIdentifier("candidate-media-tile")
                        HStack(spacing: 6) {
                            candidateCheck(item) { Text(item.name).lineLimit(1).truncationMode(.middle) }
                            Spacer(minLength: 0)
                            existingBadge(item)
                        }
                        facts(item)
                    }.onAppear { nextPage(after: item, within: items) }
                }
            }.padding(14).accessibilityIdentifier("candidate-grid")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    candidateRow(item)
                    Divider().onAppear { nextPage(after: item, within: items) }
                }
            }.padding(.horizontal, 10).accessibilityIdentifier("candidate-list")
        }
    }

    private func nextPage(after item: RecoveryCandidate, within items: [RecoveryCandidate]) {
        if items.count == limit && item.id == items.last?.id { limit += 150 }
    }

    private func openCandidate(_ item: RecoveryCandidate) {
        CandidateMediaPreview.open(item, in: Array(filteredCandidates.filter(\.canOpenPreview)), model: model)
    }

    private func candidateCheck<Label: View>(_ item: RecoveryCandidate, @ViewBuilder label: () -> Label) -> some View {
        Toggle(isOn: Binding(get: { model.candidateSelection.contains(item.id) }, set: { selected in
            if selected { model.candidateSelection.insert(item.id) } else { model.candidateSelection.remove(item.id) }
        }), label: label)
        .toggleStyle(XPCheckStyle()).accessibilityLabel(item.name).accessibilityIdentifier("catalog-candidate")
    }

    @ViewBuilder private func existingBadge(_ item: RecoveryCandidate) -> some View {
        if existing.contains(item.id) {
            Image(systemName: "checkmark.seal.fill").foregroundStyle(xpGreen).help(model.t("tip_catalog_compare"))
        }
    }

    private func facts(_ item: RecoveryCandidate) -> some View {
        HStack(spacing: 8) {
            if let date = item.date { Text(date, style: .date) }
            Text(formattedBytes(item.size)).monospacedDigit()
        }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func candidateRow(_ item: RecoveryCandidate) -> some View {
        HStack(spacing: 10) {
            candidateCheck(item) { EmptyView() }
            Button { openCandidate(item) } label: {
                HStack(spacing: 10) {
                    Label(item.name, systemImage: item.kind == .photo ? "photo" : "film").lineLimit(1)
                    existingBadge(item)
                    Spacer(minLength: 4)
                    facts(item)
                    if item.canOpenPreview { Image(systemName: "eye").frame(width: 25) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!model.canPreviewCandidates || !item.canOpenPreview)
                .help(model.t("preview")).accessibilityIdentifier("candidate-row-preview")
        }.frame(minHeight: 32)
    }

    @MainActor private func load(_ input: Input) async {
        if loadedPath != input.path {
            loadedPath = input.path
            journalCursor = nil; candidates = []; existing = []; candidatePositions = [:]; limit = 150
        }
        loadError = nil; comparing = false; comparisonIssue = false
        guard let config = model.job, config.isCatalog else { loading = false; return }
        loading = candidates.isEmpty
        repeat {
            let cursor = journalCursor
            let read = Task.detached(priority: .utility) { try RecoveryCatalog.readUpdate(config, after: cursor) }
            do {
                let update = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
                guard !Task.isCancelled, input == self.input else { return }
                apply(update)
                loadError = nil
            } catch {
                guard !Task.isCancelled, input == self.input else { return }
                loadError = error.localizedDescription
            }
            loading = false
            if input.active { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled, input == self.input else { return }
        } while input.active
        guard loadError == nil else { return }
        let records = candidates
        model.candidateSelection.formIntersection(Set(candidatePositions.keys))
        guard let disk = config.source.disk, records.contains(where: { !$0.digest.isEmpty }) else { return }
        comparing = true
        let compare = Task.detached(priority: .utility) { try RecoveryCatalog.existingMatches(records, on: disk) }
        do {
            let matched = try await withTaskCancellationHandler { try await compare.value } onCancel: { compare.cancel() }
            guard !Task.isCancelled, input == self.input else { return }
            existing = matched
            if !showExisting { model.candidateSelection.subtract(matched) }
        } catch {
            guard !Task.isCancelled, input == self.input else { return }
            comparisonIssue = true
        }
        comparing = false
    }

    private func apply(_ update: RecoveryCatalog.JournalUpdate) {
        journalCursor = update.cursor
        guard update.reset || !update.records.isEmpty else { return }
        var next = update.reset ? [] : candidates
        var positions = update.reset ? [:] : candidatePositions
        if update.reset { existing = [] }
        for candidate in update.records {
            if let position = positions[candidate.id] { next[position] = candidate }
            else { positions[candidate.id] = next.count; next.append(candidate) }
        }
        candidatePositions = positions
        candidates = next
    }
}

private struct CandidateThumbnail: View {
    let item: RecoveryCandidate
    let config: RecoveryConfig
    let disk: RecoveryDisk?
    let enabled: Bool
    let accessReady: Bool
    @ViewState private var image: NSImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Rectangle().fill(Color(red: 0.94, green: 0.95, blue: 0.96))
            if let image {
                GeometryReader { bounds in
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .accessibilityIdentifier("candidate-thumbnail-image")
                }
            } else { ClassicIcon(kind: item.kind == .video ? .film : .photo, size: 36) }
            if item.kind == .video {
                Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.65)).padding(5)
            }
        }.aspectRatio(4/3, contentMode: .fit).clipped().padding(4).background(.white)
            .overlay(Rectangle().stroke(xpEdge.opacity(0.55))).shadow(color: .black.opacity(0.12), radius: 0, x: 2, y: 2)
            .task(id: "\(config.id)/\(item.id)/\(item.sample)/\(disk?.device ?? "")/\(enabled)/\(accessReady)") {
                guard enabled, item.canOpenPreview else { return }
                let thumbnail = await CandidatePreviewAccess.shared.thumbnail(item, config: config, disk: disk)
                if !Task.isCancelled, let thumbnail { image = thumbnail }
            }
    }
}

@MainActor private final class CandidateBrowser: ObservableObject {
    let items: [RecoveryCandidate]
    @Published private(set) var position: Int
    var current: RecoveryCandidate { items[position] }

    init(items: [RecoveryCandidate], position: Int) { self.items = items; self.position = position }

    func move(by step: Int) {
        let next = position + step
        if items.indices.contains(next) { position = next }
    }
}

private struct CandidateMediaPreview: View {
    @ObservedObject var model: AppModel
    @ObservedObject var browser: CandidateBrowser
    let jobID: String
    @AppStorage("autoplayVideosOnOpen") private var autoplay = false
    @ViewState private var content: CandidateContent?
    @ViewState private var player: AVPlayer?
    @ViewState private var error: String?
    @ViewState private var zoom = 0
    @ViewState private var scale = 0
    private var image: NSImage? {
        if case .photo(let image)? = content { return image }
        return nil
    }

    @MainActor static func open(_ item: RecoveryCandidate, in items: [RecoveryCandidate], model: AppModel) {
        guard let job = model.job, model.canPreviewCandidates, let position = items.firstIndex(where: { $0.id == item.id }) else { return }
        let id = "candidate-preview-\(job.id)-\(item.id)"
        if XPUtilityWindow.raise(id) { return }
        let browser = CandidateBrowser(items: items, position: position)
        let preference = PreviewWindowSize.preferred
        let area = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        let size = preference == .maximized ? area.insetBy(dx: 4, dy: 4).size : preference.initial(in: area)
        XPUtilityWindow.open(id, model: model, titleKey: "preview", icon: "photo", size: size,
                             minimum: MediaPreviewWindow.minimum, navigate: { [weak browser, weak model] step in
            if model?.canPreviewCandidates == true { browser?.move(by: step) }
        }) { CandidateMediaPreview(model: model, browser: browser, jobID: job.id) }
    }

    var body: some View {
        let item = browser.current
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                tool(.previous, "previous_media", "candidate-preview-previous") { browser.move(by: -1) }
                    .disabled(!model.canPreviewCandidates || browser.position == 0)
                tool(.next, "next_media", "candidate-preview-next") { browser.move(by: 1) }
                    .disabled(!model.canPreviewCandidates || browser.position + 1 == browser.items.count)
                if item.kind == .photo {
                    Divider().frame(height: 18)
                    tool(.magnifyIn, "photo_zoom_in", "candidate-preview-zoom-in") { zoom += 1 }.disabled(image == nil || zoom == 6)
                    tool(.magnifyOut, "photo_zoom_out", "candidate-preview-zoom-out") { zoom -= 1 }.disabled(image == nil || zoom == -4)
                    tool(.fit, "photo_fit", "candidate-preview-fit") { zoom = 0 }.disabled(image == nil)
                }
                Spacer()
                Text(item.name).lineLimit(1).accessibilityIdentifier("candidate-preview-name")
            }.padding(.horizontal, 8).frame(height: 30).classicToolbar()
            ZStack {
                Color.black
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.white).padding()
                        .accessibilityIdentifier("candidate-preview-error")
                } else if let image {
                    ClassicPhotoViewport(image: image, item: nil, step: zoom, originalLongSide: nil,
                                         dragHelp: model.t("tip_pan_candidate")) { scale = $0 }.id(item.id)
                        .accessibilityIdentifier("candidate-preview-image")
                } else if let player { VideoSurface(player: player) }
                else { ProgressView().tint(.white) }
            }
            if let player {
                VideoPlaybackBar(player: player, language: model.language).id(ObjectIdentifier(player))
                Divider()
            }
            HStack {
                Text("\(browser.position + 1) / \(browser.items.count)").monospacedDigit()
                Spacer()
                Text(formattedBytes(item.size)).monospacedDigit()
                if image != nil { Text("\(scale)%").monospacedDigit() }
            }.font(.caption).padding(8).background(xpCream)
        }.task(id: item.id) {
            clear(); error = nil; zoom = 0
            do {
                let preview = try await model.readCandidate(item, in: jobID)
                try Task.checkCancellation()
                content = preview
                if case .video(let loader) = preview {
                    let previewPlayer = AVPlayer(playerItem: AVPlayerItem(asset: loader.asset))
                    previewPlayer.allowsExternalPlayback = false
                    player = previewPlayer
                    if autoplay { previewPlayer.play() }
                }
            } catch {
                if !Task.isCancelled {
                    self.error = error is RecoveryError ? error.localizedDescription : model.t("preview_unavailable")
                }
            }
        }.onDisappear(perform: clear)
    }

    private func clear() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil; content = nil
    }

    private func tool(_ icon: ClassicGlyph, _ label: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { ClassicIcon(kind: icon, size: 20) }
            .buttonStyle(XPButtonStyle()).help(model.t(label)).accessibilityLabel(model.t(label))
            .accessibilityIdentifier(identifier)
    }
}

struct SavedCandidatesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack {
            if let receipt = model.lastRestore, let folder = receipt.destination {
                Button { model.openFolder() } label: {
                    Label("\(receipt.recovered.count.formatted()) · \(folder.lastPathComponent)", systemImage: "folder")
                }.buttonStyle(XPButtonStyle()).help(folder.path)
            } else {
                Button { model.section = .candidates } label: {
                    Label(model.t("recoverable_media"), systemImage: "arrow.down.to.line")
                }.buttonStyle(XPButtonStyle())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
