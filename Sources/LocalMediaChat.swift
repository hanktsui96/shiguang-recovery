// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor
private final class MediaChatSession: ObservableObject {
    @Published private(set) var turns: [MediaChatTurn] = []
    @Published private(set) var report: MediaLibraryReport?
    @Published private(set) var searching = false
    @Published private(set) var working = false
    @Published private(set) var drive = ""
    @Published private(set) var checked = 0
    @Published var errorKey: String?

    private var request: Task<Void, Never>?
    private var runningID: UUID?

    func send(_ question: String, using client: LocalVisionClient, name: String, scope: MediaChatScope, workspace: RecoveryWorkspace) {
        guard request == nil else { return }
        turns.append(MediaChatTurn(role: "user", text: question))
        if turns.count > 40 { turns.removeFirst(turns.count - 40) }
        let context = turns.suffix(7).map { MediaChatTurn(role: $0.role, text: String($0.text.prefix(650))) }
        let language = workspace.current.language
        let id = UUID()
        runningID = id
        working = true
        searching = false
        drive = ""
        checked = 0
        errorKey = nil
        report = nil

        request = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            defer {
                if self.runningID == id {
                    self.runningID = nil
                    self.request = nil
                    self.working = false
                    self.searching = false
                }
            }
            do {
                let intent = try await client.mediaChat(context, model: name, language: language.rawValue)
                try Task.checkCancellation()
                if !intent.isLookup(for: question) {
                    let reply = intent.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !reply.isEmpty else { throw VisionError.response }
                    self.turns.append(MediaChatTurn(role: "assistant", text: String(reply.prefix(2200))))
                    return
                }
                if scope != .all && intent.scope != .all && intent.scope != scope {
                    self.errorKey = "chat_scope_conflict"
                    return
                }
                guard let query = MediaLibraryQuery(intent, conversation: context, limit: scope) else { throw VisionError.response }
                self.searching = true
                if query.scope != .recovered {
                    workspace.refreshDisks(showErrors: false)
                    await workspace.waitForDiskRefresh()
                    try Task.checkCancellation()
                }
                let model = workspace.current
                let jobs = model.recentJobs + (model.job.map { [$0] } ?? [])
                let disks = model.disks
                let worker = Task.detached(priority: .utility) { [weak self] in
                    var last = 0.0
                    var lastDrive = ""
                    return try await MediaLibrarySearch.search(query, jobs: jobs, disks: disks) { drive, checked in
                        let tick = ProcessInfo.processInfo.systemUptime
                        guard drive != lastDrive || tick - last > 0.35 else { return }
                        lastDrive = drive
                        last = tick
                        Task { @MainActor [weak self] in
                            guard let self, self.runningID == id else { return }
                            self.drive = drive
                            self.checked = checked
                        }
                    }
                }
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                self.report = result
                let label = result.matches == 0 ? "chat_no_matches" : "chat_matches"
                let count = result.matches == 0 ? "" : "  \(result.matches.formatted())"
                self.turns.append(MediaChatTurn(role: "assistant", text: I18n.text(label, language: language) + count))
            } catch is CancellationError {
                self.errorKey = "chat_stopped"
            } catch let error as URLError where !Task.isCancelled && [.cannotConnectToHost, .networkConnectionLost].contains(error.code) {
                self.errorKey = "vision_offline"
            } catch {
                self.errorKey = Task.isCancelled ? "chat_stopped" : "chat_failed"
            }
        }
    }

    func cancel() { request?.cancel() }
}

private final class MediaChatInput: ObservableObject {
    @Published var question = ""
    @Published var models: [String] = []
    @Published var discovery = 0
    @Published var discovering = true
    @Published var connectionMessage: String?
}

struct LocalMediaChat: View {
    @ObservedObject var workspace: RecoveryWorkspace
    @StateObject private var session = MediaChatSession()
    @StateObject private var input = MediaChatInput()
    @AppStorage("localVisionPort") private var port = "11434"
    @AppStorage("localChatModel") private var modelName = ""
    @AppStorage("localChatSearchScope") private var scope = MediaChatScope.all

    private static let windowID = "local-media-chat"

    @MainActor static func open(_ model: AppModel) {
        guard let workspace = model.workspace else { return }
        if XPUtilityWindow.raise(windowID) { return }
        XPUtilityWindow.open(windowID, model: model, titleKey: "chat_title", icon: "bubble.left.and.bubble.right",
                             size: NSSize(width: 820, height: 635), minimum: NSSize(width: 575, height: 430)) {
            LocalMediaChat(workspace: workspace)
        }
    }

    private var model: AppModel { workspace.current }
    private var trimmed: String { input.question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !session.working && !input.discovering && input.models.contains(modelName) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            transcript
            Divider()
            status
            HStack(alignment: .center, spacing: 8) {
                TextField(model.t("chat_placeholder"), text: $input.question)
                    .textFieldStyle(.plain).padding(8).background(.white).border(.gray.opacity(0.6))
                    .onSubmit(send).accessibilityIdentifier("chat-question")
                if session.working {
                    Button(model.t("cancel"), action: session.cancel).accessibilityIdentifier("chat-stop")
                } else {
                    Button(action: send) { Label(model.t("chat_send"), systemImage: "arrow.up") }
                        .disabled(!canSend || trimmed.isEmpty).accessibilityIdentifier("chat-send")
                }
            }.buttonStyle(XPButtonStyle()).padding(9)
        }
        .foregroundStyle(xpInk).font(.custom(model.language.fontName, size: 13)).background(xpCream)
        .task(id: "\(port)/\(input.discovery)") { await discover() }
        .onDisappear { session.cancel() }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: "cpu").foregroundStyle(xpBlue)
            Text("Ollama").fontWeight(.semibold)
            if input.discovering { ProgressView().controlSize(.small) }
            if !input.models.isEmpty {
                XPChoice(label: model.t("chat_title"), selection: $modelName, choices: input.models) { $0 }
                    .frame(maxWidth: 300).disabled(session.working)
                    .accessibilityIdentifier("chat-model")
            }
            Spacer(minLength: 4)
            XPChoice(label: model.t("chat_scope"), selection: $scope, choices: MediaChatScope.allCases) { model.t($0.titleKey) }
                .frame(maxWidth: 185).disabled(session.working).accessibilityIdentifier("chat-scope")
            Text("127.0.0.1").font(.system(.caption, design: .monospaced))
            TextField("11434", text: $port).textFieldStyle(.plain).padding(3).frame(width: 51)
                .background(.white).border(.gray.opacity(0.65)).disabled(session.working)
                .accessibilityLabel("Ollama TCP port")
            Button { input.discovery += 1 } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(XPButtonStyle()).disabled(session.working)
                .help(model.t("refresh")).accessibilityLabel(model.t("refresh"))
        }.padding(8).classicToolbar()
    }

    private var transcript: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.turns.isEmpty {
                        Button(model.t("chat_example")) {
                            input.question = model.t("chat_example")
                            send()
                        }.buttonStyle(XPButtonStyle()).disabled(!canSend).accessibilityIdentifier("chat-example")
                    }
                    ForEach(session.turns) { turn in
                        let user = turn.role == "user"
                        HStack {
                            if user { Spacer(minLength: 40) }
                            Text(turn.text).textSelection(.enabled).padding(9)
                                .background(user ? xpBlue.opacity(0.11) : xpCream)
                                .overlay(Rectangle().strokeBorder(xpInk.opacity(0.12)))
                            if !user { Spacer(minLength: 40) }
                        }
                    }
                    if let report = session.report {
                        MediaChatResults(report: report, workspace: workspace) {
                            session.errorKey = "chat_file_gone"
                        }.id("chat-results")
                    }
                }.padding(13)
            }
            .background(.white)
            .onChange(of: session.turns.last?.id) { _, id in
                if session.report != nil { scroll.scrollTo("chat-results", anchor: .top) }
                else if let id { scroll.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let key = session.errorKey ?? input.connectionMessage {
            Label(model.t(key), systemImage: "exclamationmark.circle")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 7)
        } else if session.working {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text(model.t(session.searching ? "chat_searching" : "chat_thinking"))
                if session.searching && !session.drive.isEmpty {
                    Text(session.drive).lineLimit(1)
                    Text(session.checked.formatted()).monospacedDigit()
                }
            }.font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 5)
        }
    }

    private func send() {
        guard canSend, !trimmed.isEmpty, let client = LocalVisionClient(port: port) else { return }
        let question = trimmed
        input.question = ""
        session.send(question, using: client, name: modelName, scope: scope, workspace: workspace)
    }

    private func discover() async {
        input.discovering = true
        input.models = []
        input.connectionMessage = nil
        defer { if !Task.isCancelled { input.discovering = false } }
        guard let client = LocalVisionClient(port: port) else { input.connectionMessage = "vision_offline"; return }
        do {
            try await Task.sleep(for: .milliseconds(220))
            let models = try await client.chatModels()
            try Task.checkCancellation()
            input.models = models
            if !models.contains(modelName) { modelName = models.first ?? "" }
            if models.isEmpty { input.connectionMessage = "chat_no_model" }
        } catch {
            if !Task.isCancelled { input.connectionMessage = "vision_offline" }
        }
    }
}

private struct MediaChatResults: View {
    let report: MediaLibraryReport
    @ObservedObject var workspace: RecoveryWorkspace
    let missing: () -> Void

    private var model: AppModel { workspace.current }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let query = report.query
            let parameters = [query.yearLabel ?? "", model.t(query.kind.rawValue), model.t(query.scope.titleKey),
                              query.disk, query.keyword].filter { !$0.isEmpty }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                Text(parameters.joined(separator: " · ")).lineLimit(2)
            }.font(.caption).padding(8).frame(maxWidth: .infinity, alignment: .leading).classicToolbar()

            ForEach(report.groups) { group in
                DisclosureGroup {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(group.files) { hit in
                            Button { open(hit) } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: hit.media.kind == .photo ? "photo" : "film").foregroundStyle(xpBlue)
                                    Text(hit.media.name).truncationMode(.middle).lineLimit(1)
                                    Spacer(minLength: 5)
                                    if let date = hit.date { Text(date).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                                    Image(systemName: hit.job == nil ? "folder" : "arrow.up.right.square")
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(hit.media.url.path).accessibilityIdentifier("chat-hit-file")
                        }
                    }.padding(.top, 5)
                } label: {
                    HStack(spacing: 7) {
                        ClassicIcon(kind: .drive, size: 23)
                        Text(group.location.name).lineLimit(1).truncationMode(.middle)
                        Text(model.t(group.location.origin == .mounted ? "chat_origin_mounted" : "chat_scope_recovered"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 5)
                        Text(group.files.count.formatted()).monospacedDigit()
                    }
                }.padding(7).background(xpBlue.opacity(0.055)).accessibilityIdentifier("chat-drive-group")
            }
            HStack(spacing: 10) {
                stat("chat_checked_locations", report.locationsChecked)
                if report.query.yearLabel != nil && report.unknownDates > 0 { stat("chat_undated", report.unknownDates) }
                if report.unreadable > 0 { stat("chat_unreadable", report.unreadable) }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func stat(_ key: String, _ count: Int) -> some View {
        Text(model.t(key) + "  " + count.formatted())
    }

    private func open(_ hit: MediaLibraryHit) {
        guard hit.media.isCurrentFile else { missing(); return }
        if let job = hit.job {
            workspace.show(job)
            workspace.current.openMedia(hit.media, newWindow: true)
        } else if model.disks.flatMap(\.volumes).contains(where: { volume in
            guard volume.device == hit.volume, let root = volume.mountPoint else { return false }
            return hit.media.url.path.hasPrefix(root + "/")
        }) {
            NSWorkspace.shared.activateFileViewerSelecting([hit.media.url])
        } else { missing() }
    }
}
