import SwiftUI
import AppKit
import QuickLookThumbnailing
import Combine
import AVFoundation

let xpBlue = Color(red: 0.04, green: 0.25, blue: 0.77)
let xpInk = Color(red: 0.10, green: 0.14, blue: 0.20)
let xpCream = Color(red: 0.93, green: 0.92, blue: 0.87)
private let xpEdge = Color(red: 0.48, green: 0.53, blue: 0.61)
let xpGreen = Color(red: 0.20, green: 0.49, blue: 0.23)
let xpGold = Color(red: 0.93, green: 0.65, blue: 0.20)

@main
struct ShiguangRecoveryApp: App {
    @StateObject private var workspace: RecoveryWorkspace
    init() {
        let args = CommandLine.arguments
        let folder = args.firstIndex(of: "--browse-results").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1], isDirectory: true) : nil }
        let file = args.firstIndex(of: "--preview-file").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        _workspace = StateObject(wrappedValue: RecoveryWorkspace(model: AppModel(initialResultsFolder: folder, initialMedia: file)))
    }
    var body: some Scene {
        WindowGroup {
            RecoveryWindow(model: workspace.current).environmentObject(workspace)
        }
        .defaultSize(width: 1180, height: 810)
        .windowStyle(.hiddenTitleBar)
        .commands { RecoveryCommands(model: workspace.current) }
        Settings { PlaybackSettings(model: workspace.current) }
            .windowResizability(.contentSize)
    }
}

private enum PlaybackPreference {
    static let autoplay = "autoplayVideosOnOpen"
}

private struct PlaybackSettings: View {
    @ObservedObject var model: AppModel
    @AppStorage(PlaybackPreference.autoplay) private var autoplay = false
    @AppStorage(PreviewWindowSize.preferenceKey) private var windowSize: PreviewWindowSize = .large
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle(isOn: $autoplay) {
                Label(model.t("autoplay_on_open"), systemImage: "play.rectangle")
            }.toggleStyle(.checkbox).accessibilityIdentifier("video-autoplay-setting")
            Picker(model.t("preview_window_size"), selection: $windowSize) {
                ForEach(PreviewWindowSize.allCases, id: \.self) { size in Text(model.t(size.label)).tag(size) }
            }.pickerStyle(.menu).fixedSize().accessibilityIdentifier("browser-size-setting")
        }
        .font(.custom(model.language.fontName, size: 14)).foregroundStyle(xpInk).tint(xpBlue)
        .padding(24).frame(minWidth: 320, alignment: .leading).background(xpCream)
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
    }
}

private struct RecoveryWindow: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Group {
            if model.showingOpening {
                OpeningView(language: model.language, finish: model.leaveOpening)
            } else {
                RootView()
            }
        }
        .environmentObject(model)
        .background(WindowSetup(title: model.showingOpening ? model.t("summer_album") : "拾光恢復"))
        .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 1000, minHeight: 690)
    }
}

private struct RecoveryCommands: SwiftUI.Commands {
    @ObservedObject var model: AppModel
    var body: some SwiftUI.Commands {
        CommandGroup(replacing: .newItem) {
            Button(model.t("new_scan"), action: model.newScan).keyboardShortcut("n").disabled(model.showingOpening)
            Button(model.t("new_gallery_window")) { GalleryWindow.open(model) }
                .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.job == nil)
            Button(model.t("open_job"), action: model.openExistingJob).keyboardShortcut("o").disabled(model.showingOpening)
        }
        CommandGroup(after: .help) {
            Button(model.t("summer_replay"), action: model.replayOpening).disabled(model.showingOpening)
            Button(model.t("help_menu")) {
                if let url = Bundle.main.url(forResource: "使用說明", withExtension: "txt") { NSWorkspace.shared.open(url) }
            }
            Button(model.t("permissions")) { openPermissions() }
        }
        CommandGroup(after: .windowArrangement) {
            Button(model.t("recenter_preview")) { MediaPreviewPresenter.recenter(model) }
                .keyboardShortcut("0", modifiers: [.command, .option])
            Button(model.t("tile_previews")) { MediaPreviewPresenter.tile() }
        }
    }
}

private func openPermissions() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
}

private struct WindowSetup: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { DispatchQueue.main.async { configure(view.window) } }
    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.backgroundColor = NSColor(xpCream)
    }
}

struct XPButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(xpInk)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(LinearGradient(colors: configuration.isPressed || selected ? [Color(red: 0.80, green: 0.87, blue: 0.97), .white] : [.white, xpCream], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? xpBlue : xpEdge, lineWidth: selected ? 1.5 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct ToolButton: View {
    var icon: String
    var title: String
    var tint: Color = xpBlue
    var action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 21, weight: .medium)).foregroundStyle(tint).frame(width: 25, height: 23) }
            .buttonStyle(XPButtonStyle()).help(title).accessibilityLabel(title)
    }
}

private struct RootView: View {
    @EnvironmentObject var workspace: RecoveryWorkspace
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            TitleBar()
            MenuBar()
            Toolbar()
            HStack(spacing: 0) {
                Sidebar().frame(width: 216)
                Rectangle().fill(xpEdge.opacity(0.55)).frame(width: 1)
                Group {
                    switch model.section {
                    case .scan: ScanView()
                    case .results: ResultsView()
                    case .history: HistoryView()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
            }
            StatusBar()
        }
        .font(.custom(model.language.fontName, size: 14))
        .foregroundStyle(xpInk).tint(xpBlue)
        .background(xpCream)
        .overlay(Rectangle().stroke(xpBlue, lineWidth: 2))
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
        .onReceive(timer) { _ in workspace.poll() }
        .modifier(MediaBrowserPresentation())
        .alert(model.t(RawDiskAccessDenied.matches(model.error ?? "") ? "permissions" : "title"), isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            if RawDiskAccessDenied.matches(model.error ?? "") {
                Button(model.t("permissions"), action: openPermissions)
            }
            Button(model.t("ok")) { model.error = nil }
        } message: {
            Text(RawDiskAccessDenied.matches(model.error ?? "") ? model.t("disk_access_help") : model.error ?? "")
        }
    }
}

private struct TitleBar: View {
    @EnvironmentObject var model: AppModel
    var title: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            DriveLogo().frame(width: 26, height: 26)
            Text(title ?? model.decorative("title")).font(.custom(model.language.fontName, size: 17).weight(.bold)).shadow(color: .black.opacity(0.5), radius: 0, x: 1, y: 1)
            if model.demoMode { Text("DEMO").font(.system(size: 11, weight: .bold, design: .monospaced)).padding(.horizontal, 6).padding(.vertical, 3).background(.white.opacity(0.2)) }
            Spacer()
            chrome("minus", title: model.t("minimize")) { NSApp.keyWindow?.miniaturize(nil) }
            chrome("square", title: model.t("maximize")) { NSApp.keyWindow?.zoom(nil) }
            chrome("xmark", title: model.t("close"), red: true) { NSApp.keyWindow?.performClose(nil) }
        }
        .foregroundStyle(.white).padding(.horizontal, 9).frame(height: 40)
        .background(LinearGradient(stops: [.init(color: Color(red: 0.30, green: 0.62, blue: 1), location: 0), .init(color: xpBlue, location: 0.22), .init(color: Color(red: 0.02, green: 0.33, blue: 0.87), location: 0.84), .init(color: xpBlue, location: 1)], startPoint: .top, endPoint: .bottom))
    }
    private func chrome(_ icon: String, title: String, red: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 12, weight: .bold)).frame(width: 25, height: 24).background(LinearGradient(colors: red ? [Color(red: 1, green: 0.60, blue: 0.42), Color(red: 0.77, green: 0.15, blue: 0.09)] : [.white.opacity(0.45), .white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)).overlay(RoundedRectangle(cornerRadius: 3).stroke(.white.opacity(0.9))).clipShape(RoundedRectangle(cornerRadius: 3)) }
            .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

struct DriveLogo: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(LinearGradient(colors: [Color(red: 1, green: 0.90, blue: 0.36), xpGold], startPoint: .topLeading, endPoint: .bottomTrailing)).rotationEffect(.degrees(-8))
            Image(systemName: "photo.fill").font(.system(size: 15)).foregroundStyle(.white).rotationEffect(.degrees(-8)).shadow(color: .brown.opacity(0.6), radius: 0, x: 1, y: 1)
            Circle().fill(xpGreen).frame(width: 4, height: 4).offset(x: 8, y: 8)
        }.padding(2).accessibilityHidden(true)
    }
}

private struct MenuBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 18) {
            Menu(model.t("file_menu")) {
                Button(model.t("new_scan"), action: model.newScan)
                Button(model.t("new_gallery_window")) { GalleryWindow.open(model) }.disabled(model.job == nil)
                Button(model.t("open_job"), action: model.openExistingJob)
                Button(model.t("image"), action: model.chooseImage)
                Divider()
                Button(model.t("quit")) { NSApp.terminate(nil) }
            }
            Menu(model.t("view_menu")) {
                ForEach(AppSection.allCases) { section in Button(model.t(section.key)) { model.section = section } }
                Divider()
                Button(model.t("recenter_preview")) { MediaPreviewPresenter.recenter(model) }.disabled(model.previewItem == nil)
                Button(model.t("tile_previews")) { MediaPreviewPresenter.tile() }
                Toggle(model.t("thumbnails"), isOn: $model.hideThumbnails)
            }
            Menu(model.t("tools_menu")) {
                SettingsLink { Label(model.t("settings"), systemImage: "gearshape") }
                Divider()
                Button(model.t("compare"), action: model.startComparison).disabled(model.busy || model.job?.source.isDevice != true || model.demoMode)
                Button(model.t("stop_compare"), action: model.stopComparison).disabled(!model.comparisonRunning)
                Button(model.t("readonly_mount"), action: model.mountSourceReadOnly).disabled(model.busy || model.job?.source.isDevice != true || model.demoMode)
                Button(model.t("log"), action: model.openLog).disabled(model.job == nil || model.demoMode)
            }
            Menu(model.t("help_menu")) {
                Button(model.t("summer_replay"), action: model.replayOpening)
                Button(model.t("permissions"), action: openPermissions)
                Button("GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/hanktsui96/shiguang-recovery")!) }
            }
            Spacer()
        }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 13).padding(.vertical, 5)
    }
}

private extension AppSection {
    var key: String { switch self { case .scan: return "scan"; case .results: return "files"; case .history: return "history" } }
}

private struct Toolbar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 7) {
            ToolButton(icon: "externaldrive.fill", title: model.t("new_scan"), tint: xpGold) { model.newScan() }
            ToolButton(icon: "folder.badge.plus", title: model.t("open_job"), tint: xpGold) { model.openExistingJob() }
            Divider().frame(height: 30).padding(.horizontal, 3)
            if model.state?.phase == .scanning || model.state?.phase == .preparing {
                ToolButton(icon: "pause.fill", title: model.t("tip_pause")) { model.pause() }
            } else if model.canResume {
                ToolButton(icon: "play.fill", title: model.t("tip_resume"), tint: xpGreen) { model.resume() }.disabled(model.demoMode)
            } else {
                ToolButton(icon: "play.fill", title: model.t("tip_start"), tint: xpGreen) { model.start() }.disabled(!model.canStart)
            }
            ToolButton(icon: model.comparisonRunning ? "stop.circle" : "rectangle.on.rectangle.slash", title: model.t(model.comparisonRunning ? "stop_compare" : "tip_compare"), tint: xpGreen) {
                if model.comparisonRunning { model.stopComparison() } else { model.startComparison() }
            }.disabled(model.busy || model.job?.source.isDevice != true || model.demoMode)
            ToolButton(icon: "folder.fill", title: model.t("folder"), tint: xpGold) { model.openFolder() }.disabled(model.job == nil || model.demoMode)
            ToolButton(icon: "arrow.clockwise", title: model.t("refresh")) { model.refreshDisks(); model.refreshIndex(force: true); model.pollComparison() }.disabled(model.refreshing || model.demoMode)
            Spacer()
            Image(systemName: "lock.shield.fill").foregroundStyle(xpGreen).help(model.t("tip_source")).accessibilityLabel(model.t("read_only"))
            SettingsLink { Image(systemName: "gearshape").frame(width: 22, height: 22) }
                .buttonStyle(.plain).help(model.t("settings")).accessibilityLabel(model.t("settings"))
            LanguageMenu()
        }.padding(.horizontal, 10).padding(.vertical, 9)
        .background(LinearGradient(colors: [.white, xpCream], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { Rectangle().fill(xpEdge.opacity(0.5)).frame(height: 1) }
    }
}

private struct LanguageMenu: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Menu {
            ForEach(InterfaceLanguage.allCases) { language in
                Button { model.chooseLanguage(language) } label: {
                    if model.language == language && !model.martianMode { Label(language.name, systemImage: "checkmark") } else { Text(language.name) }
                }
            }
            Divider()
            Menu("火星文 · Mars") {
                ForEach(MartianProfile.allCases) { profile in Button(profile.name) { model.chooseMartian(profile) } }
            }
        } label: {
            HStack(spacing: 5) { Image(systemName: "globe").font(.system(size: 19)); Text(model.language.short).font(.system(size: 12, weight: .bold)) }
        }.menuStyle(.borderlessButton).fixedSize().frame(width: 80).help(model.t("tip_language")).accessibilityLabel(model.language.name)
    }
}

private struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 1) {
                ForEach(AppSection.allCases) { section in
                    Button { model.section = section } label: {
                        HStack(spacing: 10) {
                            Image(systemName: section.icon).font(.system(size: 19)).frame(width: 25)
                            Text(model.decorative(section.key)).lineLimit(1)
                            Spacer()
                        }.padding(.horizontal, 12).padding(.vertical, 11)
                        .foregroundStyle(model.section == section ? xpBlue : xpInk)
                        .background(model.section == section ? .white : .white.opacity(0.35))
                    }.buttonStyle(.plain)
                }
            }.overlay(Rectangle().stroke(.white, lineWidth: 1))
            if model.section == .results {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ExistingFilter.allCases) { filter in FilterRow(filter: filter) }
                }.background(.white.opacity(0.8)).overlay(Rectangle().stroke(.white, lineWidth: 1))
                Toggle(isOn: $model.hideThumbnails) { Image(systemName: "photo.stack").font(.system(size: 17)) }
                    .toggleStyle(.checkbox).help(model.t("thumbnails")).accessibilityLabel(model.t("thumbnails"))
            }
            Spacer(minLength: 8)
            HomePicture().frame(height: 134).overlay(Rectangle().stroke(.white, lineWidth: 4)).shadow(color: xpBlue.opacity(0.15), radius: 0, x: 2, y: 2)
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.fill").foregroundStyle(xpGold)
                Text(model.job?.source.name ?? model.source?.name ?? model.t("source")).lineLimit(1).truncationMode(.middle)
            }.font(.custom(model.language.fontName, size: 12)).help(model.job?.source.name ?? model.t("tip_source"))
        }.padding(14)
        .background(LinearGradient(colors: [Color(red: 0.77, green: 0.84, blue: 0.98), Color(red: 0.64, green: 0.74, blue: 0.92)], startPoint: .top, endPoint: .bottom))
    }
}

private struct FilterRow: View {
    @EnvironmentObject var model: AppModel
    var filter: ExistingFilter
    private var icon: String { switch filter { case .exclude: return "rectangle.on.rectangle.slash"; case .all: return "square.grid.2x2"; case .existing: return "checkmark.seal.fill"; case .unmatched: return "photo.badge.magnifyingglass"; case .pending: return "hourglass" } }
    private var count: Int {
        let c = model.comparisonCounts
        switch filter { case .exclude: return c.unmatched + c.pending; case .all: return c.existing + c.unmatched + c.pending; case .existing: return c.existing; case .unmatched: return c.unmatched; case .pending: return c.pending }
    }
    var body: some View {
        Button { model.existingFilter = filter } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 20).foregroundStyle(filter == .existing ? xpGreen : xpBlue)
                Text(model.t(filter.key)).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                Text(count.formatted()).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }.padding(.horizontal, 9).padding(.vertical, 10).background(model.existingFilter == filter ? xpBlue.opacity(0.12) : .clear)
        }.buttonStyle(.plain).font(.custom(model.language.fontName, size: 12))
            .help(model.t(filter == .existing ? "tip_existing" : filter == .unmatched ? "tip_unmatched" : filter == .pending ? "tip_pending" : "tip_exclude"))
    }
}

private struct HomePicture: View {
    var body: some View {
        GeometryReader { geometry in
            if let url = Bundle.main.url(forResource: "guangdong-home-2000", withExtension: "png"), let picture = NSImage(contentsOf: url) {
                Image(nsImage: picture).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
            } else { Color(red: 0.55, green: 0.73, blue: 0.63) }
        }.accessibilityHidden(true)
    }
}

private struct ScanView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            if model.job != nil { ProgressStrip() }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sourceBox
                    destinationBox
                    HStack(spacing: 22) {
                        Toggle(isOn: $model.photos) { Label(model.t("photo"), systemImage: "photo.fill") }
                        Toggle(isOn: $model.videos) { Label(model.t("video"), systemImage: "film.fill") }
                        Toggle(isOn: $model.keepBroken) { Image(systemName: "puzzlepiece.extension") }
                            .help(model.t("tip_broken")).accessibilityLabel(model.t("keep_broken"))
                    }.toggleStyle(.checkbox).disabled(model.busy || model.job != nil)
                    HStack {
                        Spacer()
                        if model.state?.phase == .scanning || model.state?.phase == .preparing {
                            Button(action: model.pause) { Label(model.t("pause"), systemImage: "pause.fill") }.buttonStyle(XPButtonStyle())
                        } else if model.job != nil && !model.canResume && !model.busy && model.state?.phase != .completed {
                            Button(action: model.retry) { Label(model.t("retry"), systemImage: "arrow.clockwise") }
                                .buttonStyle(XPButtonStyle()).disabled(model.demoMode)
                        } else {
                            Button { if model.canResume { model.resume() } else { model.start() } } label: {
                                Label(model.t(model.canResume ? "resume" : "start"), systemImage: "play.fill").foregroundStyle(xpGreen)
                            }.buttonStyle(XPButtonStyle()).disabled(model.demoMode || (!model.canResume && !model.canStart))
                        }
                    }
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var sourceBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(model.t("source")).foregroundStyle(xpBlue)
                Spacer()
                Button(action: model.chooseImage) { Image(systemName: "doc.badge.plus") }
                    .buttonStyle(.plain).help(model.t("tip_image")).accessibilityLabel(model.t("image"))
            }
            if model.disks.isEmpty && model.imageSource == nil {
                Button(action: model.refreshDisks) { Label(model.t("no_drives"), systemImage: "externaldrive") }
                    .buttonStyle(XPButtonStyle()).disabled(model.refreshing)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 10)], alignment: .leading, spacing: 9) {
                ForEach(model.disks, id: \.device) { disk in
                    let selected = model.selectedDiskID == disk.id
                    Button { model.chooseDisk(disk) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "externaldrive.fill").font(.system(size: 25)).foregroundStyle(xpGold)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(disk.name).lineLimit(1).truncationMode(.middle)
                                if let session = model.workspace?.session(for: RecoverySource(disk: disk)), session.job != nil {
                                    DiskStatus(session: session)
                                } else {
                                    Text(formattedBytes(disk.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 2)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(xpBlue)
                        }.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(XPButtonStyle(selected: selected)).help(disk.name).accessibilityLabel(disk.name)
                }
            }
            if let source = model.imageSource { Label(source.name, systemImage: "doc.zipper").lineLimit(1) }
        }
    }
    private var destinationBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(model.t("destination")).foregroundStyle(xpBlue)
            Button { model.chooseDestination() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(xpGold)
                    Text(model.destinationLabel).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Image(systemName: "ellipsis")
                }.padding(5)
            }.buttonStyle(XPButtonStyle()).help(model.destination.path).disabled(model.busy || model.job != nil || model.demoMode)
        }
    }
}

private struct DiskStatus: View {
    @ObservedObject var session: AppModel
    var body: some View {
        HStack(spacing: 6) {
            Text(session.phaseTitle)
            if let state = session.state, state.phase == .scanning { Text(state.scanSpeedLabel()).monospacedDigit() }
        }.lineLimit(1).font(.caption).foregroundStyle(.secondary)
    }
}

private struct XPProgress: View {
    var fraction: Double
    var green = true
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white)
                HStack(spacing: 2) {
                    ForEach(0..<max(0, Int((geometry.size.width - 5) / 9 * min(1, max(0, fraction)))), id: \.self) { _ in
                        Rectangle().fill(LinearGradient(colors: green ? [Color(red: 0.61, green: 0.85, blue: 0.40), xpGreen, Color(red: 0.42, green: 0.73, blue: 0.28)] : [.cyan, xpBlue], startPoint: .top, endPoint: .bottom)).frame(width: 7)
                    }
                }.padding(3)
            }.overlay(Rectangle().stroke(xpEdge))
        }.frame(height: 16).accessibilityValue("\(Int(fraction * 100))%")
    }
}

private struct ProgressStrip: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 9) {
            if let state = model.state {
                HStack(spacing: 12) {
                    Image(systemName: state.phase == .paused ? "pause.circle.fill" : state.phase == .failed ? "exclamationmark.triangle.fill" : "externaldrive.fill").foregroundStyle(state.phase == .failed ? .orange : xpBlue).frame(width: 22)
                    Text(model.phaseTitle).frame(width: 110, alignment: .leading).lineLimit(1)
                    XPProgress(fraction: state.fraction)
                    Label(state.scanSpeedLabel(), systemImage: "speedometer")
                        .font(.system(size: 11, design: .monospaced)).monospacedDigit()
                        .frame(width: 110, alignment: .trailing)
                        .help(model.t("tip_scan_speed")).accessibilityLabel(model.t("scan_speed") + " " + state.scanSpeedLabel())
                    Text("\(formattedBytes(state.offset)) / \(formattedBytes(state.total))").font(.system(size: 11, design: .monospaced)).frame(width: 180, alignment: .trailing)
                    if RawDiskAccessDenied.matches(state.message) {
                        Button(action: openPermissions) { Image(systemName: "lock.trianglebadge.exclamationmark") }
                            .buttonStyle(.plain).help(model.t("disk_access_help")).accessibilityLabel(model.t("permissions"))
                    } else {
                        Button { model.openLog() } label: { Image(systemName: "doc.text.magnifyingglass") }.buttonStyle(.plain).help(state.message).accessibilityLabel(model.t("log")).disabled(model.demoMode)
                    }
                }
            }
            if let comparison = model.comparison {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle.slash").foregroundStyle(xpGreen).frame(width: 22)
                    Text(model.t(model.comparisonRunning ? ["mapping", "embedded"].contains(comparison.phase) ? comparison.phase : "matching" : comparison.phase == "complete" ? "complete" : ["failed", "error"].contains(comparison.phase) ? "failed" : "paused")).frame(width: 110, alignment: .leading).lineLimit(1)
                    XPProgress(fraction: fraction(comparison))
                    Text(progress(comparison)).font(.system(size: 11, design: .monospaced)).frame(width: 180, alignment: .trailing)
                    Image(systemName: comparison.sourceErrors + comparison.readErrors > 0 ? "exclamationmark.triangle" : "checkmark.shield").help(comparison.message.isEmpty ? model.t(comparison.sourceErrors + comparison.readErrors > 0 ? "tip_catalog_errors" : "tip_compare") : comparison.message)
                }
            }
        }.font(.custom(model.language.fontName, size: 12)).padding(.horizontal, 18).padding(.vertical, 12).background(Color(red: 0.96, green: 0.97, blue: 0.99)).overlay(alignment: .bottom) { Rectangle().fill(xpEdge.opacity(0.35)).frame(height: 1) }
    }
    private func counts(_ c: ComparisonSnapshot) -> (Int, Int) {
        if c.phase == "mapping" { return (c.sourceMapped ?? 0, c.sourceCount) }
        if c.phase == "embedded" { return (c.embeddedChecked ?? 0, c.embeddedTotal ?? 0) }
        return (c.checked, c.total)
    }
    private func fraction(_ c: ComparisonSnapshot) -> Double { let (a,b) = counts(c); return b > 0 ? Double(a) / Double(b) : 0 }
    private func progress(_ c: ComparisonSnapshot) -> String { let (a,b) = counts(c); return "\(a.formatted()) / \(b.formatted())" }
}

private struct GalleryPageBoundary: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}

private struct ResultsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            if model.job != nil { ProgressStrip() }
            HStack(spacing: 8) {
                ForEach([MediaKind.all, .photo, .video, .fragment], id: \.self) { kind in
                    Button { model.mediaFilter = kind } label: {
                        Image(systemName: kind == .all ? "square.grid.2x2" : kind == .photo ? "photo" : kind == .video ? "film" : "puzzlepiece.extension").frame(width: 20, height: 18)
                    }.buttonStyle(XPButtonStyle(selected: model.mediaFilter == kind)).help(model.t(kind == .all ? "all" : kind == .photo ? "photo" : kind == .video ? "video" : "fragments")).accessibilityLabel(model.t(kind == .all ? "all" : kind == .photo ? "photo" : kind == .video ? "video" : "fragments"))
                }
                Button { model.favoritesOnly.toggle() } label: {
                    Image(systemName: model.favoritesOnly ? "star.fill" : "star").frame(width: 20, height: 18)
                        .foregroundStyle(model.favoritesOnly ? xpGold : xpInk)
                }.buttonStyle(XPButtonStyle(selected: model.favoritesOnly))
                    .help(model.t("favorites_only")).accessibilityLabel(model.t("favorites_only"))
                    .accessibilityAddTraits(model.favoritesOnly ? .isSelected : []).accessibilityIdentifier("gallery-favorites")
                Spacer()
                MediaYearMenu()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(model.t("search"), text: $model.search).textFieldStyle(.plain)
                }.padding(7).frame(width: 200).background(.white).overlay(Rectangle().stroke(xpEdge.opacity(0.6)))
            }.padding(13).background(xpCream.opacity(0.6))
            if model.filteredItems.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: model.indexing || model.resultsUpdating ? "hourglass" : model.favoritesOnly ? "star" : "photo.on.rectangle.angled").font(.system(size: 50, weight: .light)).foregroundStyle(xpBlue.opacity(0.55))
                    Text(model.t(model.indexing || model.resultsUpdating ? "indexing" : "empty")).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 18)], spacing: 20) {
                                ForEach(model.filteredItems.prefix(model.limit)) { item in MediaTile(item: item) }
                            }.padding(18)
                            if !model.resultsUpdating && model.filteredItems.count > model.limit {
                                let boundary = model.limit
                                GeometryReader { edge in
                                    let remaining = edge.frame(in: .named("gallery-viewport")).minY - viewport.size.height
                                    Color.clear.preference(key: GalleryPageBoundary.self, value: remaining < 240 ? boundary : nil)
                                }.frame(height: 1).accessibilityHidden(true)
                            }
                        }.coordinateSpace(name: "gallery-viewport").background(.white).accessibilityIdentifier("media-grid")
                        .onPreferenceChange(GalleryPageBoundary.self) { boundary in
                            if let boundary { model.loadNextPage(after: boundary) }
                        }
                        .onChange(of: model.galleryAnchor) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }
        }
    }
}

private struct MediaYearMenu: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Menu {
            Button(model.t("all_years")) { model.clearYearFilter() }
            Button(model.t("year_range")) { model.yearRangeEditor = true }
            ForEach(model.mediaYears, id: \.self) { year in
                Button(String(year)) { model.selectYear(year) }
            }
            Button(model.t("unknown_date")) { model.selectYear(0) }
            Divider()
            Toggle(model.t("oldest_first"), isOn: $model.oldestFirst)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.cataloging || model.videoCataloging ? "hourglass" : "calendar")
                Text(label).lineLimit(1)
            }
        }.menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 155).help(model.t("tip_media_date"))
            .popover(isPresented: $model.yearRangeEditor) { MediaYearRangeEditor().environmentObject(model) }
    }
    private var label: String {
        if let from = model.yearStart, let to = model.yearEnd { return "\(from)–\(to)" }
        return model.selectedYear.map { $0 == 0 ? model.t("unknown_date") : String($0) } ?? model.t("all_years")
    }
}

@MainActor private final class YearRangeFields: ObservableObject {
    @Published var from = ""
    @Published var to = ""
    var valid: Bool { guard let a = Int(from), let b = Int(to) else { return false }; return a >= 1900 && b <= Calendar.current.component(.year, from: Date()) + 1 && a <= b }
}
private struct MediaYearRangeEditor: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var fields = YearRangeFields()
    var body: some View {
        VStack(spacing: 15) {
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundStyle(xpBlue)
                TextField(model.t("from_year"), text: $fields.from).frame(width: 68)
                Text("–")
                TextField(model.t("to_year"), text: $fields.to).frame(width: 68)
            }.textFieldStyle(.roundedBorder).font(.system(size: 16, design: .monospaced))
            HStack {
                Toggle(model.t("include_unknown_dates"), isOn: $model.includeUnknownDates).toggleStyle(.checkbox)
                Spacer()
                Button { if let from = Int(fields.from), let to = Int(fields.to) { model.applyYearRange(from, to) } } label: { Image(systemName: "checkmark").foregroundStyle(xpGreen) }
                    .buttonStyle(XPButtonStyle()).disabled(!fields.valid).accessibilityLabel(model.t("ok"))
            }
        }.font(.custom(model.language.fontName, size: 13)).padding(18).frame(width: 275).background(xpCream)
            .onAppear { fields.from = String(model.yearStart ?? model.mediaYears.first ?? 1900); fields.to = String(model.yearEnd ?? model.mediaYears.last ?? Calendar.current.component(.year, from: Date())) }
    }
}

private final class ThumbnailCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NSImage?, Never>?
    private var completed = false
    func register(_ value: CheckedContinuation<NSImage?, Never>) {
        lock.lock()
        if completed { lock.unlock(); value.resume(returning: nil) }
        else { continuation = value; lock.unlock() }
    }
    func finish(_ image: NSImage?) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let value = continuation; continuation = nil
        lock.unlock()
        value?.resume(returning: image)
    }
}

private final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    let cache = NSCache<NSString, NSImage>()
    let misses = NSCache<NSString, NSNumber>()
    let limiter = AsyncWorkLimiter(limit: 3)
    init() { cache.countLimit = 200; cache.totalCostLimit = 48 * 1024 * 1024; misses.countLimit = 1500 }
    func image(for item: RecoveredMedia) async -> NSImage? {
        let key = "\(item.url.path):\(item.size):\(item.modified.timeIntervalSince1970)"
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if misses.object(forKey: key as NSString) != nil { return nil }
        guard await limiter.acquire() else { return nil }
        let result: NSImage?
        if Task.isCancelled { result = nil }
        else if let cached = cache.object(forKey: key as NSString) { result = cached }
        else if misses.object(forKey: key as NSString) != nil { result = nil }
        else { result = await render(item) }
        await limiter.release()
        guard !Task.isCancelled else { return nil }
        if let result { cache.setObject(result, forKey: key as NSString, cost: 340 * 340 * 4) }
        else { misses.setObject(true, forKey: key as NSString) }
        return result
    }
    private func render(_ item: RecoveredMedia) async -> NSImage? {
        if item.kind == .photo, let decoded = await PhotoRenderer.shared.thumbnail(for: item, maxPixelSize: 340) {
            return NSImage(cgImage: decoded, size: .zero)
        }
        guard !Task.isCancelled else { return nil }
        let triedVideo = item.kind == .video && !["mov", "mp4", "m4v"].contains(item.url.pathExtension.lowercased())
        if triedVideo,
           let decoded = await VideoDecoder.thumbnail(for: item, maxPixelSize: 340) {
            return NSImage(cgImage: decoded, size: .zero)
        }
        guard !Task.isCancelled else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 340, height: 250), scale: 1, representationTypes: .thumbnail)
        let completion = ThumbnailCompletion()
        let quickLook: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completion.register(continuation)
                if Task.isCancelled { completion.finish(nil); return }
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { result, _ in completion.finish(result?.nsImage) }
                if Task.isCancelled { QLThumbnailGenerator.shared.cancel(request); completion.finish(nil) }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
            completion.finish(nil)
        }
        guard !Task.isCancelled else { return nil }
        if let quickLook { return quickLook }
        if item.kind == .video && !triedVideo, let decoded = await VideoDecoder.thumbnail(for: item, maxPixelSize: 340) {
            return NSImage(cgImage: decoded, size: .zero)
        }
        return nil
    }
}

@MainActor private final class TilePreview: ObservableObject {
    @Published var thumbnail: NSImage?
    @Published var loaded = false
    private var generation = UUID()
    func load(_ item: RecoveredMedia) async {
        let token = UUID(); generation = token
        let image = await ThumbnailCache.shared.image(for: item)
        guard !Task.isCancelled, generation == token else { return }
        thumbnail = image; loaded = true
    }
    func clear() { generation = UUID(); thumbnail = nil; loaded = false }
}

private struct MediaTile: View {
    @EnvironmentObject var model: AppModel
    let item: RecoveredMedia
    @StateObject private var preview = TilePreview()
    private var status: String { model.matchStatus(item) }
    private var statusIcon: String { status == "existing" ? "checkmark.seal.fill" : status == "unmatched" ? "magnifyingglass" : status == "error" ? "exclamationmark.triangle.fill" : "hourglass" }
    private var tooltip: String {
        let key = status == "existing" ? (model.match(for: item)?.reason.hasPrefix("embedded_sha256:") == true ? "tip_embedded" : "tip_existing") : status == "unmatched" ? "tip_unmatched" : "tip_pending"
        return model.t(key) + (status == "existing" ? "\n" + (model.match(for: item)?.original ?? "") : "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { model.openMedia(item) } label: {
                ZStack(alignment: .bottomTrailing) {
                    Rectangle().fill(Color(red: 0.94, green: 0.95, blue: 0.96))
                    if let thumbnail = preview.thumbnail {
                        GeometryReader { geometry in Image(nsImage: thumbnail).resizable().scaledToFit().frame(width: geometry.size.width, height: geometry.size.height) }
                    } else {
                        Image(systemName: item.isVideoFile ? "film" : "photo").font(.system(size: 35, weight: .light)).foregroundStyle(xpEdge)
                    }
                    if item.isVideoFile { Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white).padding(8).background(.black.opacity(0.65)).padding(5) }
                    if item.isBroken { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(xpGold).padding(5).background(.white.opacity(0.9)).padding(5) }
                }.aspectRatio(4/3, contentMode: .fit).clipped().padding(4).background(.white).overlay(Rectangle().stroke(xpEdge.opacity(0.55))).shadow(color: .black.opacity(0.12), radius: 0, x: 2, y: 2)
            }.buttonStyle(.plain)
                .overlay {
                    MediaFileHandle(file: { item }, toolTip: model.t("tip_preview") + "\n" + model.t("drag_to_copy"),
                                    onClick: { model.openMedia(item) }).accessibilityHidden(true)
                }
                .accessibilityLabel(item.name).accessibilityIdentifier("media-tile")
                .accessibilityAction(named: Text(model.t("copy_file"))) { MediaTransfer.copyFile(item) }
            HStack(spacing: 6) {
                Image(systemName: statusIcon).foregroundStyle(status == "existing" ? xpGreen : xpBlue).help(tooltip).accessibilityLabel(model.t(status == "error" ? "error" : status))
                Text(item.name).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay {
                        MediaFileHandle(file: { item }, toolTip: model.t("drag_to_copy") + " · ⌘C", highlightsFocus: true)
                            .accessibilityHidden(true)
                    }
                if model.favorites.contains(item.id) { Image(systemName: "star.fill").foregroundStyle(xpGold).accessibilityHidden(true) }
            }.font(.custom(model.language.fontName, size: 12))
            HStack { Text(model.mediaDate(for: item) ?? item.url.pathExtension.uppercased()); Spacer(); Text(formattedBytes(item.size)) }.font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).help(model.t("tip_media_date"))
        }
        .task(id: "\(item.id):\(item.size):\(item.modified.timeIntervalSince1970)") { await preview.load(item) }
        .onDisappear { preview.clear() }
        .contextMenu {
            Button(model.t("files")) { model.openMedia(item) }
            Button(model.t("open_new_window")) { model.openMedia(item, newWindow: true) }
            Button { MediaTransfer.copyFile(item) } label: { Label(model.t("copy_file"), systemImage: "doc.on.doc") }
            Button(model.t(model.favorites.contains(item.id) ? "favorite_remove" : "favorite_add")) { model.toggleFavorite(item) }
            Button(model.t("open_external")) { NSWorkspace.shared.open(item.url) }
            Button(model.t("reveal")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            if let original = model.match(for: item)?.original, status == "existing", !original.isEmpty {
                Button(model.t("original_reveal")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: original)]) }
            }
        }
    }
}

@MainActor private final class PreviewSession: ObservableObject {
    @Published var showsInfo = false
    @Published var showsVision = false
    @Published var inspection: (item: RecoveredMedia, details: MediaDetails)?
    @Published var image: NSImage?
    @Published var player: AVPlayer?
    @Published var loading = true
    @Published var failureKey: String?
    @Published var isExcerpt = false
    private var prepared: PreparedVideo?
    private var retry: Task<Void, Never>?
    private var observation: NSKeyValueObservation?
    private var playbackFailure: AnyCancellable?
    private var generation = UUID()
    private var playWhenReady = false

    func load(_ media: RecoveredMedia) async {
        stop()
        let token = generation
        loading = true; failureKey = nil
        if media.isVideoFile {
            playWhenReady = UserDefaults.standard.bool(forKey: PlaybackPreference.autoplay)
            await loadVideo(media, token: token)
        } else if media.kind == .photo {
            let decoded = await PhotoRenderer.shared.thumbnail(for: media, maxPixelSize: 2400)
            guard generation == token, !Task.isCancelled else { return }
            image = decoded.map { NSImage(cgImage: $0, size: .zero) }
            failureKey = image == nil ? "preview_unavailable" : nil; loading = false
        } else {
            failureKey = "preview_unavailable"; loading = false
        }
    }
    private func loadVideo(_ media: RecoveredMedia, token: UUID, compatibilityOnly: Bool = false) async {
        do {
            let video = try await VideoDecoder.prepare(for: media, compatibilityOnly: compatibilityOnly)
            guard generation == token, !Task.isCancelled else { return }
            prepared = video; isExcerpt = video.proxy?.isExcerpt == true
            let item = AVPlayerItem(asset: video.asset)
            player = AVPlayer(playerItem: item)
            observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.player?.currentItem === item else { return }
                    if item.status == .readyToPlay {
                        self.loading = false
                        if self.playWhenReady {
                            self.playWhenReady = false
                            self.player?.play()
                        }
                    }
                    else if item.status == .failed { self.playbackFailed(item, media: media, token: token) }
                }
            }
            playbackFailure = NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.playbackFailed(item, media: media, token: token) }
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            switch error as? VideoPreviewError {
            case .changed: failureKey = "preview_changed"
            case .decoderMissing: failureKey = "preview_needs_ffmpeg"
            default: failureKey = "preview_unavailable"
            }
            loading = false
        }
    }
    private func playbackFailed(_ item: AVPlayerItem, media: RecoveredMedia, token: UUID) {
        guard generation == token, player?.currentItem === item else { return }
        let canRetry = prepared?.proxy == nil
        if player?.timeControlStatus != .paused { playWhenReady = true }
        clearPlayer()
        if canRetry {
            loading = true
            retry = Task { await loadVideo(media, token: token, compatibilityOnly: true) }
        } else {
            failureKey = "preview_unavailable"; loading = false
        }
    }
    private func clearPlayer() {
        observation = nil; playbackFailure = nil
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        prepared = nil; isExcerpt = false
    }
    func stop() {
        generation = UUID()
        playWhenReady = false
        retry?.cancel(); retry = nil
        clearPlayer(); image = nil
    }
}

@MainActor private final class GalleryWindow: NSWindowController, NSWindowDelegate {
    private static var openWindows: [ObjectIdentifier: GalleryWindow] = [:]
    static func open(_ source: AppModel) {
        guard let model = source.makeGallery(), let job = model.job else { return }
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1100, height: 740)
        let size = NSSize(width: min(960, screen.width), height: min(680, screen.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let controller = GalleryWindow(window: window)
        openWindows[ObjectIdentifier(window)] = controller
        window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed
        window.title = model.t("files") + " · " + job.source.name
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true; window.isMovableByWindowBackground = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        let content = VStack(spacing: 0) { TitleBar(title: window.title); ResultsView() }
            .modifier(MediaBrowserPresentation()).environmentObject(model)
            .foregroundStyle(xpInk).tint(xpBlue).background(xpCream).preferredColorScheme(.light)
            .ignoresSafeArea(.container, edges: .top)
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        window.contentViewController = host; window.contentMinSize = NSSize(width: 540, height: 300)
        let offset = CGFloat((openWindows.count - 1) % 5) * 24
        window.setFrame(NSRect(x: min(screen.maxX-size.width, screen.midX-size.width/2+offset),
                               y: max(screen.minY, screen.midY-size.height/2-offset),
                               width:size.width, height:size.height), display:false)
        window.delegate = controller
        NSApp.addWindowsItem(window, title: window.title, filename: false)
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        NSApp.removeWindowsItem(window)
        window.contentViewController = nil
        Self.openWindows.removeValue(forKey: ObjectIdentifier(window))
    }
}

private struct MediaBrowserPresentation: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshFavorites()
                model.refreshVisionLabels()
            }
            .background(MediaPreviewPresenter(model: model).frame(width: 0, height: 0))
    }
}

struct MediaBrowserContent: View {
    @ObservedObject var document: MediaDocument
    let zoom: () -> Void
    var body: some View {
        if document.isOpen { MediaPreview(document: document, item: document.cursor.current, zoom: zoom) }
    }
}

private struct MediaPreview: View {
    @ObservedObject var document: MediaDocument
    @EnvironmentObject var model: AppModel
    let item: RecoveredMedia
    @StateObject private var session = PreviewSession()
    let zoom: () -> Void
    private func edge(_ direction: ResizeEdges) -> PreviewResizeHandle {
        PreviewResizeHandle(edge: direction, label: model.t("resize_window"))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: item.isVideoFile ? "film" : "photo")
                    Text(item.name).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("browser-filename")
                }
                .overlay {
                    MediaFileHandle(file: { document.isOpen ? document.cursor.current : nil }, toolTip: model.t("drag_to_copy"), previewShortcut: true)
                        .accessibilityHidden(true)
                }
                Spacer().frame(minWidth: 10, minHeight: 24).overlay { PreviewTitleDrag() }
                Button { session.showsVision.toggle() } label: {
                    Image(systemName: model.tags(for: item).isEmpty ? "tag" : "tag.fill").frame(width: 24, height: 22)
                }.help(model.t("local_vision")).accessibilityLabel(model.t("local_vision")).accessibilityIdentifier("browser-vision")
                    .popover(isPresented: $session.showsVision) { VisionPanel(item: item, document: document).id(item).environmentObject(model) }
                Button { MediaTransfer.copyFile(document.cursor.current) } label: {
                    Image(systemName: "doc.on.doc").frame(width: 24, height: 22)
                }.help(model.t("copy_file") + " (⌘C)").accessibilityLabel(model.t("copy_file")).accessibilityIdentifier("browser-copy")
                let favorite = model.favorites.contains(item.id)
                Button { model.toggleFavorite(item) } label: {
                    Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.yellow : .white)
                        .frame(width: 24, height: 22)
                }.help(model.t(favorite ? "favorite_remove" : "favorite_add"))
                    .accessibilityLabel(model.t(favorite ? "favorite_remove" : "favorite_add")).accessibilityIdentifier("browser-favorite")
                Button { session.showsInfo.toggle() } label: {
                    Image(systemName: session.showsInfo ? "info.circle.fill" : "info.circle").frame(width: 24, height: 22)
                }.help(model.t("file_info")).accessibilityLabel(model.t("file_info")).accessibilityIdentifier("browser-info")
                Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "folder") }
                    .help(model.t("reveal")).accessibilityLabel(model.t("reveal"))
                Button(action: zoom) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help(model.t("maximize")).accessibilityLabel(model.t("maximize")).accessibilityIdentifier("browser-zoom")
                Button { model.closePreview(document) } label: { Image(systemName: "xmark") }
                    .keyboardShortcut(.cancelAction).help(model.t("close")).accessibilityLabel(model.t("close"))
                    .accessibilityIdentifier("browser-close")
            }.buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(.white)
                .padding(14).background(LinearGradient(colors: [xpBlue, Color(red: 0.19, green: 0.46, blue: 0.90)], startPoint: .top, endPoint: .bottom))
            GeometryReader { viewport in
              HStack(spacing: 0) {
                ZStack {
                    Color.black
                    if session.failureKey == nil {
                        if let player = session.player { VideoSurface(player: player) }
                        if let image = session.image { Image(nsImage: image).resizable().scaledToFit().padding(8) }
                    }
                    if session.loading { ProgressView().controlSize(.large).tint(.white) }
                    if let failureKey = session.failureKey {
                        Label(model.t(failureKey), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.white).help(model.t("tip_preview_unavailable"))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if item.kind == .photo {
                            MediaFileHandle(file: { document.isOpen ? document.cursor.current : nil }, toolTip: model.t("drag_to_copy")).accessibilityHidden(true)
                        }
                    }
                if session.showsInfo {
                    Divider()
                    MediaInspector(item: item, session: session).frame(width: min(226, viewport.size.width * 0.4))
                }
              }
            }
            if let player = session.player {
                VideoPlaybackBar(player: player, language: model.language).id(ObjectIdentifier(player))
                Divider()
            }
            HStack(spacing: 12) {
                Button { model.movePreview(by: -1, in: document) } label: { Image(systemName: "chevron.left").frame(width: 14) }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(!document.cursor.hasPrevious)
                    .opacity(document.cursor.hasPrevious ? 1 : 0.4)
                    .help(model.t("previous_media")).accessibilityLabel(model.t("previous_media")).accessibilityIdentifier("browser-previous")
                let cursor = document.cursor
                Text("\(cursor.position + 1) / \(cursor.offsets.count)").monospacedDigit().accessibilityIdentifier("browser-position")
                Button { model.movePreview(by: 1, in: document) } label: { Image(systemName: "chevron.right").frame(width: 14) }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(!document.cursor.hasNext)
                    .opacity(document.cursor.hasNext ? 1 : 0.4)
                    .help(model.t("next_media")).accessibilityLabel(model.t("next_media")).accessibilityIdentifier("browser-next")
                Spacer()
                Text(item.url.pathExtension.uppercased())
                if session.isExcerpt {
                    Label(model.t("preview_excerpt"), systemImage: "film")
                        .help(model.t("preview_excerpt") + " (≤ \(TransportPreview.clipSeconds) s)")
                }
                Text(formattedBytes(item.size))
                PreviewResizeHandle(edge: .corner, label: model.t("resize_window")).frame(width: 16, height: 16)
            }.font(.system(size: 11, design: .monospaced)).buttonStyle(XPButtonStyle()).padding(10).background(xpCream)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(Rectangle().stroke(xpBlue, lineWidth: 2).allowsHitTesting(false))
            .overlay(alignment: .leading) { edge(.left).frame(width: 5).frame(maxHeight: .infinity) }
            .overlay(alignment: .trailing) { edge(.right).frame(width: 5).frame(maxHeight: .infinity) }
            .overlay(alignment: .top) { edge(.top).frame(height: 5).frame(maxWidth: .infinity) }
            .overlay(alignment: .bottom) { edge(.bottom).frame(height: 5).frame(maxWidth: .infinity) }
            .task(id: item) { await session.load(item) }
            .onDisappear { session.stop() }
    }
}

private struct MediaInspector: View {
    @EnvironmentObject var model: AppModel
    let item: RecoveredMedia
    @ObservedObject var session: PreviewSession
    private var photo: PhotoFacts? { model.photoCatalog.facts(for: item) }
    private var video: VideoFacts? { model.videoCatalog.facts(for: item) }
    private var details: MediaDetails {
        if let inspection = session.inspection, inspection.item == item { return inspection.details }
        return MediaDetails(photo: photo, video: video)
    }
    private func row(_ key: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.t(key)).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        let info = details
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                row(info.dateLabel, info.date ?? (session.inspection?.item == item || photo != nil || video != nil ? model.t("unknown_date") : "…"))
                if item.modified != .distantPast {
                    row("modified_date", item.modified.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: model.language.rawValue))))
                }
                Divider()
                row("file_format", item.url.pathExtension.uppercased())
                row("file_size", formattedBytes(item.size))
                if let pixels = info.pixels { row("dimensions", pixels) }
                if let duration = info.duration { row("media_duration", duration) }
                row("file_location", item.url.deletingLastPathComponent().path)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(15)
        }.background(xpCream).accessibilityIdentifier("browser-inspector")
            .task(id: item) {
                let value = await MediaDetails.read(item, photo: photo, video: video)
                guard !Task.isCancelled else { return }
                session.inspection = (item, value)
            }
    }
}

private struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(model.recentJobs, id: \.id) { job in
                    Button { model.selectJob(job) } label: {
                        HStack(spacing: 15) {
                            Image(systemName: "externaldrive.fill").font(.system(size: 29)).foregroundStyle(xpGold)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(job.source.name)
                                Text(job.createdAt.formatted(date: .numeric, time: .shortened)).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let state = try? JobFiles.scanState(job) {
                                Text(model.t(state.phase == .completed ? "complete" : state.phase.rawValue)).font(.custom(model.language.fontName, size: 12))
                            }
                            Image(systemName: "folder.fill").foregroundStyle(xpGold)
                        }.padding(18).background(model.job?.id == job.id ? xpBlue.opacity(0.08) : .white)
                    }.buttonStyle(.plain).help(job.jobPath)
                    Divider()
                }
                if model.recentJobs.isEmpty { Image(systemName: "clock.arrow.circlepath").font(.system(size: 48, weight: .light)).foregroundStyle(xpEdge).padding(80) }
            }
        }
    }
}

private struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.state?.phase == .paused ? "pause.fill" : "externaldrive").foregroundStyle(xpBlue)
            Text(model.phaseTitle).lineLimit(1)
            Divider().frame(height: 16)
            Text(model.filteredItems.count.formatted())
            Spacer()
            Text(formattedBytes(model.index.bytes)).font(.system(size: 11, design: .monospaced))
            Divider().frame(height: 16)
            Image(systemName: "lock.fill").foregroundStyle(xpGreen).help(model.t("tip_source"))
            Text(model.t("read_only"))
        }.font(.custom(model.language.fontName, size: 12)).padding(.horizontal, 13).frame(height: 29)
        .background(xpCream).overlay(alignment: .top) { Rectangle().fill(xpEdge.opacity(0.5)).frame(height: 1) }
    }
}
