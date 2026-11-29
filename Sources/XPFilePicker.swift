// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

enum XPFileChoice: String {
    case image, destination, job
    var titleKey: String { self == .job ? "open_job" : rawValue }
    var directoriesOnly: Bool { self != .image }

    @MainActor func startFolder(_ model: AppModel) -> URL {
        switch self {
        case .image:
            if let path = model.imageSource?.imagePath { return URL(fileURLWithPath: path).deletingLastPathComponent() }
            return FileManager.default.homeDirectoryForCurrentUser
        case .job: return model.job?.jobURL.deletingLastPathComponent() ?? model.destination
        case .destination: return model.destination
        }
    }
}

private struct PickerEntry: Identifiable {
    let url: URL
    let directory: Bool
    var id: URL { url }
}

@MainActor private final class PickerLocation: ObservableObject {
    @Published var folder: URL
    @Published var address: String
    @Published var selection: URL?
    @Published var entries: [PickerEntry] = []
    @Published var loading = true
    @Published var error: String?
    @Published var showHidden = false

    init(start: URL) {
        let initial = start.standardizedFileURL
        folder = initial
        address = initial.path
    }
    func visit(_ url: URL) {
        selection = nil
        let next = url.standardizedFileURL
        address = next.path
        if next != folder { loading = true; entries = []; error = nil; folder = next }
    }
    func list(directoriesOnly: Bool) async {
        let current = folder, hidden = showHidden
        loading = true
        do {
            let entries = try await Task.detached(priority: .userInitiated) {
                let urls = try FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey],
                    options: hidden ? [] : [.skipsHiddenFiles])
                return urls.compactMap { url -> PickerEntry? in
                    let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true || url.hasDirectoryPath
                    return !directoriesOnly || directory ? PickerEntry(url: url, directory: directory) : nil
                }.sorted { a, b in
                    if a.directory != b.directory { return a.directory }
                    return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
                }
            }.value
            try Task.checkCancellation()
            guard current == folder, hidden == showHidden else { return }
            self.entries = entries; error = nil
        } catch {
            guard !Task.isCancelled, current == folder, hidden == showHidden else { return }
            entries = []; self.error = error.localizedDescription
        }
        loading = false
    }
}

struct XPFilePicker: View {
    let kind: XPFileChoice
    @ObservedObject var model: AppModel
    let id: String
    @StateObject private var location: PickerLocation
    private let places: [URL]

    @MainActor static func open(_ kind: XPFileChoice, model: AppModel) {
        guard (kind != .destination || !model.busy) && (kind != .job || !model.demoMode) else { return }
        let id = "xp-picker-" + kind.rawValue + "-" + String(describing: ObjectIdentifier(model))
        XPUtilityWindow.open(id, model: model, titleKey: kind.titleKey, icon: kind == .image ? "opticaldisc" : "folder",
                             size: NSSize(width: 720, height: 470), minimum: NSSize(width: 480, height: 310)) {
            XPFilePicker(kind: kind, model: model, id: id)
        }
    }
    private init(kind: XPFileChoice, model: AppModel, id: String) {
        self.kind = kind; self.model = model; self.id = id
        _location = StateObject(wrappedValue: PickerLocation(start: kind.startFolder(model)))
        let fm = FileManager.default
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        places = [fm.homeDirectoryForCurrentUser] + volumes
    }
    private var candidate: URL {
        if location.address != location.folder.path {
            let path = (location.address as NSString).expandingTildeInPath
            return URL(fileURLWithPath: path, relativeTo: location.folder).standardizedFileURL
        }
        return location.selection ?? location.folder
    }
    private func choose(_ url: URL) {
        do {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { throw CocoaError(.fileReadNoSuchFile) }
            if kind == .image && directory.boolValue { location.visit(url); return }
            guard directory.boolValue == kind.directoriesOnly else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR), userInfo: [NSFilePathErrorKey: url.path]) }
            switch kind {
            case .image: try model.chooseImage(at: url)
            case .destination: model.chooseDestination(at: url)
            case .job: try model.openExistingJob(at: url)
            }
            XPUtilityWindow.close(id)
        } catch { location.error = error.localizedDescription }
    }
    private func followAddress() {
        var directory: ObjCBool = false
        let url = candidate
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue { location.visit(url) }
        else { choose(url) }
    }
    private func systemPicker() {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == id }) else { return }
        let panel = NSOpenPanel()
        panel.title = model.t(kind.titleKey)
        panel.directoryURL = location.folder
        panel.canChooseDirectories = kind.directoriesOnly
        panel.canChooseFiles = !kind.directoriesOnly
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { result in
            if result == .OK, let url = panel.url { choose(url) }
        }
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { location.visit(location.folder.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(XPButtonStyle()).help(location.folder.deletingLastPathComponent().path)
                    .disabled(location.folder.path == "/")
                TextField(model.t("file_location"), text: $location.address).textFieldStyle(.plain)
                    .padding(5).background(.white).border(.gray).onSubmit(followAddress)
                    .accessibilityIdentifier("picker-address")
                Button(action: followAddress) { Image(systemName: "arrow.right") }
                    .buttonStyle(XPButtonStyle()).help(model.t("choose"))
            }
            HStack(spacing: 1) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(places, id: \.self) { place in
                            Button { location.visit(place) } label: {
                                Label(place.path == "/" ? "/" : place.lastPathComponent, systemImage: place == places.first ? "house.fill" : "externaldrive.fill")
                                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(5)
                            }.buttonStyle(.plain).help(place.path)
                        }
                    }
                }.padding(5).frame(width: 140).background(xpCream)
                List(location.entries, selection: $location.selection) { entry in
                    HStack(spacing: 7) {
                        ClassicIcon(kind: entry.directory ? .folder : .diskette, size: 18)
                        Text(entry.url.lastPathComponent).lineLimit(1)
                        Spacer()
                    }.contentShape(Rectangle()).tag(entry.url)
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            if entry.directory { location.visit(entry.url) } else { choose(entry.url) }
                        })
                }.listStyle(.plain).scrollContentBackground(.hidden).background(.white)
                    .overlay { if location.loading { ProgressView().controlSize(.small) } }
            }.border(.gray.opacity(0.65))
            if let error = location.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Finder…", action: systemPicker).help(model.t("choose"))
                Spacer()
                Button(model.t("cancel")) { XPUtilityWindow.close(id) }.keyboardShortcut(.cancelAction)
                Button(model.t("ok")) { choose(candidate) }
                    .disabled(location.address == location.folder.path && !kind.directoriesOnly && location.selection == nil)
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("picker-confirm")
            }.buttonStyle(XPButtonStyle())
        }
        .padding(12).background(xpCream)
        .background {
            Button("") { location.showHidden.toggle() }.keyboardShortcut(".", modifiers: [.command, .shift]).hidden()
        }
        .task(id: "\(location.folder.absoluteString) \(location.showHidden)") { await location.list(directoriesOnly: kind.directoriesOnly) }
    }
}
