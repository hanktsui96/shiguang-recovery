// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

@MainActor private final class VisionPanelState: ObservableObject {
    @Published var models: [String] = []
    @Published var refresh = 0
    @Published var discovering = false
    @Published var message: String?
    @Published var attempt: UUID?
}

struct VisionPanel: View {
    @EnvironmentObject var model: AppModel
    let item: RecoveredMedia
    @ObservedObject var document: MediaDocument
    @AppStorage("localVisionPort") private var port = "11434"
    @AppStorage("localVisionModel") private var selected = ""
    @StateObject private var panel = VisionPanelState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "cpu").foregroundStyle(xpBlue)
                Text("Ollama").fontWeight(.semibold)
                Spacer()
                Text("127.0.0.1").font(.system(.caption, design: .monospaced))
                TextField("11434", text: $port).textFieldStyle(.plain).padding(3).frame(width: 49).background(.white).border(.gray).accessibilityLabel("Ollama TCP port")
                    .disabled(panel.attempt != nil)
                Button { panel.refresh += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help(model.t("refresh")).accessibilityLabel(model.t("refresh")).disabled(panel.attempt != nil)
            }
            if !panel.models.isEmpty {
                XPChoice(label: model.t("local_vision"), selection: $selected, choices: panel.models) { $0 }
                    .disabled(panel.attempt != nil).accessibilityIdentifier("vision-model-picker")
            }
            if let message = panel.message { Text(model.t(message)).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if panel.discovering || panel.attempt != nil { ProgressView().controlSize(.small) }
                Spacer()
                if panel.attempt != nil {
                    Button(model.t("cancel")) { panel.attempt = nil }
                } else {
                    Button { panel.attempt = UUID() } label: { Label(model.t("analyze_media"), systemImage: "viewfinder") }
                        .buttonStyle(XPButtonStyle()).disabled(panel.discovering || !panel.models.contains(selected)).accessibilityIdentifier("vision-analyze")
                }
            }
            let tags = model.tags(for: item)
            if !tags.isEmpty {
                Divider()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 78))], alignment: .leading, spacing: 5) {
                    ForEach(tags, id: \.self) { tag in
                        Button(tag) { model.search = tag; model.closePreview(document) }
                            .buttonStyle(XPButtonStyle()).lineLimit(2).help(model.visionLabels[item.id]?.model ?? tag)
                            .accessibilityIdentifier("vision-tag")
                    }
                }
            }
        }
        .padding(13).frame(width: 336).background(xpCream).foregroundStyle(xpInk).tint(xpBlue).preferredColorScheme(.light)
        .task(id: "\(port)/\(panel.refresh)") {
            panel.models = []; panel.message = nil
            guard let client = LocalVisionClient(port: port) else { panel.discovering = false; panel.message = "vision_offline"; return }
            panel.discovering = true
            do {
                try await Task.sleep(for: .milliseconds(230))
                let names = try await client.models()
                try Task.checkCancellation()
                panel.models = names
                if !names.contains(selected), let first = names.first { selected = first }
                if names.isEmpty { panel.message = "vision_no_model" }
            } catch {
                if Task.isCancelled { return }
                panel.message = "vision_offline"
            }
            panel.discovering = false
        }
        .task(id: panel.attempt) {
            guard let token = panel.attempt, let jobID = model.job?.id, let client = LocalVisionClient(port: port) else { return }
            let name = selected
            panel.message = nil
            do {
                let tags = try await client.classify(item, model: name, language: model.language.rawValue)
                try Task.checkCancellation()
                guard panel.attempt == token, document.isOpen, document.cursor.current == item else { return }
                if !model.saveVisionLabels(tags, model: name, item: item, jobID: jobID) { panel.message = "preview_changed" }
            } catch {
                guard !Task.isCancelled, panel.attempt == token else { return }
                switch error {
                case VisionError.noVision: panel.message = "vision_no_model"
                case VisionError.unreadable, is VideoPreviewError: panel.message = "preview_unavailable"
                case let error as URLError where error.code == .cannotConnectToHost: panel.message = "vision_offline"
                default: panel.message = "vision_failed"
                }
            }
            if panel.attempt == token { panel.attempt = nil }
        }
        .onDisappear { panel.attempt = nil }
    }
}
