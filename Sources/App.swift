import SwiftUI
import AppKit
import QuickLookThumbnailing
import Combine
import AVFoundation

let xpBlue = Color(red: 0.04, green: 0.25, blue: 0.77)
let xpInk = Color(red: 0.10, green: 0.14, blue: 0.20)
let xpCream = Color(red: 0.93, green: 0.92, blue: 0.87)
let xpEdge = Color(red: 0.48, green: 0.53, blue: 0.61)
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
    }
}

private enum PlaybackPreference {
    static let autoplay = "autoplayVideosOnOpen"
}

private struct PlaybackSettings: View {
    static func open(_ model: AppModel) {
        XPUtilityWindow.open("playback-settings", model: model, titleKey: "settings", icon: "gearshape",
                             size: NSSize(width: 490, height: 240), minimum: NSSize(width: 345, height: 190)) {
            PlaybackSettings(model: model)
        }
    }
    @ObservedObject var model: AppModel
    @AppStorage(PlaybackPreference.autoplay) private var autoplay = false
    @AppStorage("classicCRTTexture") private var texture = true
    @AppStorage(PreviewWindowSize.preferenceKey) private var windowSize: PreviewWindowSize = .large
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle(isOn: $autoplay) {
                Label(model.t("autoplay_on_open"), systemImage: "play.rectangle")
            }.toggleStyle(XPCheckStyle()).accessibilityIdentifier("video-autoplay-setting")
            HStack(spacing: 12) {
                Text(model.t("preview_window_size"))
                XPChoice(label: model.t("preview_window_size"), selection: $windowSize, choices: PreviewWindowSize.allCases) {
                    model.t($0.label)
                }.frame(minWidth: 120, maxWidth: 190).accessibilityIdentifier("browser-size-setting")
            }
            Toggle(model.t("crt_texture"), isOn: $texture).toggleStyle(XPCheckStyle())
                .accessibilityIdentifier("classic-texture-setting")
        }
        .font(.custom(model.language.fontName, size: 14)).foregroundStyle(xpInk).tint(xpBlue)
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(xpCream)
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
    }
}

private struct RecoveryWindow: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var workspace: RecoveryWorkspace
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            TitleBar()
            RootView()
        }
        .xpWindowBorder()
        .onReceive(timer) { _ in workspace.poll() }
        .modifier(MediaBrowserPresentation())
        .modifier(RecoveryErrors(model: model))
        .environmentObject(model)
        .background(WindowSetup(title: "拾光恢復"))
        .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 1000, minHeight: 690)
    }
}

private struct RecoveryCommands: SwiftUI.Commands {
    @ObservedObject var model: AppModel
    var body: some SwiftUI.Commands {
        CommandGroup(replacing: .appSettings) {
            Button(model.t("settings")) { PlaybackSettings.open(model) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button(model.t("new_scan"), action: model.newScan).keyboardShortcut("n")
            Button(model.t("new_gallery_window")) { GalleryWindow.open(model) }
                .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.job == nil)
            Button(model.t("open_job")) { XPFilePicker.open(.job, model: model) }.keyboardShortcut("o")
            Button(model.t("dupe_title")) { DuplicatePanel.open(model) }.disabled(model.job == nil || model.demoMode)
        }
        CommandGroup(replacing: .help) {
            Button(model.t("feature_manual")) { FeatureManualWindow.open(model) }
                .keyboardShortcut("/", modifiers: .command)
            Divider()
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
        XPWindowAppearance.apply(to: window)
    }
}

struct XPButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(xpInk)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(LinearGradient(colors: configuration.isPressed || selected ? [Color(red: 0.80, green: 0.87, blue: 0.97), .white] : [.white, xpCream], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? xpBlue : xpEdge, lineWidth: selected ? 1.5 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct ToolButton: View {
    let icon: ClassicGlyph
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { ClassicIcon(kind: icon, size: 24).padding(2) }
            .buttonStyle(XPButtonStyle()).help(title).accessibilityLabel(title)
    }
}

private struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            MenuBar()
            Toolbar()
            if model.state?.phase.active == true || model.comparisonRunning ||
                (model.job != nil && [.scan, .candidates, .results].contains(model.section)) {
                ProgressStrip()
            }
            HStack(spacing: 0) {
                Sidebar().frame(width: 185)
                Divider()
                Group {
                    switch model.section {
                    case .current: SourceMediaView()
                    case .scan: ScanView()
                    case .candidates: CandidateRecoveryView()
                    case .results:
                        if model.job?.isCatalog == true { SavedCandidatesView() } else { ResultsView() }
                    case .history: HistoryView()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
            }
            StatusBar()
        }
        .font(.custom(model.language.fontName, size: 14)).foregroundStyle(xpInk).tint(xpBlue)
        .background(xpCream)
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
    }
}

private struct RecoveryErrors: ViewModifier {
    @ObservedObject var model: AppModel
    func body(content: Content) -> some View {
        content
        .disabled(model.error != nil)
        .accessibilityHidden(model.error != nil)
        .overlay {
            if let message = model.error {
                ZStack {
                    Color.black.opacity(0.24).contentShape(Rectangle()).onTapGesture {}
                    VStack(spacing: 0) {
                        let denied = RawDiskAccessDenied.matches(message)
                        XPPanelHeader(title: model.t(denied ? "permissions" : "title"), icon: "exclamationmark.triangle",
                                      closeLabel: model.t("close")) { model.error = nil }
                        VStack(alignment: .trailing, spacing: 18) {
                            ScrollView {
                                Text(denied ? model.t("disk_access_help") : message).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                            }.frame(maxHeight: 110)
                            HStack {
                                if denied {
                                    Button(model.t("permissions")) { model.error = nil; openPermissions() }
                                }
                                Button(model.t("ok")) { model.error = nil }.keyboardShortcut(.defaultAction)
                            }.buttonStyle(XPButtonStyle())
                        }.padding(18)
                    }.frame(width: 440).foregroundStyle(xpInk).background(xpCream).xpWindowBorder()
                        .shadow(radius: 8).accessibilityIdentifier("xp-error-dialog")
                        .onExitCommand { model.error = nil }
                }
            }
        }
    }
}

private struct TitleBar: View {
    @EnvironmentObject var model: AppModel
    var title: String? = nil
    var body: some View {
        XPTitleBar(title: title ?? model.decorative("title"), language: model.language, showsDemo: model.demoMode)
    }
}

struct DriveLogo: View {
    var body: some View {
        Image(decorative: ClassicGlyph.computer.image, scale: 1).resizable().interpolation(.none).aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

private struct MenuBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 18) {
            Menu(model.t("file_menu")) {
                Button(model.t("new_scan"), action: model.newScan)
                Button(model.t("new_gallery_window")) { GalleryWindow.open(model) }.disabled(model.job == nil)
                Button(model.t("open_job")) { XPFilePicker.open(.job, model: model) }
                Button(model.t("image")) { XPFilePicker.open(.image, model: model) }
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
                Button(model.t("dupe_title")) { DuplicatePanel.open(model) }.disabled(model.job == nil || model.demoMode)
                Button { PlaybackSettings.open(model) } label: { Label(model.t("settings"), systemImage: "gearshape") }
                Divider()
                Button(model.t("compare"), action: model.startComparison).disabled(model.busy || model.job?.source.isDevice != true || model.demoMode)
                Button(model.t("stop_compare"), action: model.stopComparison).disabled(!model.comparisonRunning)
                Button(model.t("readonly_mount"), action: model.mountSourceReadOnly).disabled(model.busy || model.job?.source.isDevice != true || model.demoMode)
                Button(model.t("log"), action: model.openLog).disabled(model.job == nil || model.demoMode)
            }
            Menu(model.t("help_menu")) {
                Button { FeatureManualWindow.open(model) } label: { Label(model.t("feature_manual"), systemImage: "book") }
                Divider()
                Button(model.t("permissions"), action: openPermissions)
                Button("GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/hanktsui96/shiguang-recovery")!) }
            }
            Spacer()
        }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 9).frame(height: 23).font(.system(size: 12)).classicToolbar()
    }
}

private extension AppSection {
    var key: String {
        switch self {
        case .current: return "current_media"
        case .scan: return "scan"
        case .candidates: return "recoverable_media"
        case .results: return "files"
        case .history: return "history"
        }
    }
    var glyph: ClassicGlyph {
        switch self {
        case .current: return .photo
        case .scan: return .computer
        case .candidates: return .compare
        case .results: return .folder
        case .history: return .clock
        }
    }
}

private struct Toolbar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 7) {
            ToolButton(icon: .drive, title: model.t("new_scan")) { model.newScan() }
            ToolButton(icon: .diskette, title: model.t("open_job")) { XPFilePicker.open(.job, model: model) }
            Divider().frame(height: 30).padding(.horizontal, 3)
            if model.state?.phase == .scanning || model.state?.phase == .preparing {
                ToolButton(icon: .pause, title: model.t("tip_pause")) { model.pause() }
            } else if model.canResume {
                ToolButton(icon: .next, title: model.t("tip_resume")) { model.resume() }.disabled(model.demoMode)
            } else {
                ToolButton(icon: .next, title: model.t("tip_start_catalog")) { model.start() }.disabled(!model.canStart)
            }
            ToolButton(icon: model.comparisonRunning ? .pause : .compare, title: model.t(model.comparisonRunning ? "stop_compare" : "tip_compare")) {
                if model.comparisonRunning { model.stopComparison() } else { model.startComparison() }
            }.disabled(model.busy || model.job?.source.isDevice != true || model.job?.isCatalog == true || model.demoMode)
            ToolButton(icon: .folder, title: model.t("folder")) { model.openFolder() }.disabled(model.resultFolder == nil || model.demoMode)
            ToolButton(icon: .refresh, title: model.t("refresh")) { model.refreshDisks(); model.refreshIndex(force: true); model.pollComparison() }.disabled(model.refreshing || model.demoMode)
            Spacer()
            Image(systemName: "lock.shield.fill").foregroundStyle(xpGreen).help(model.t("tip_source")).accessibilityLabel(model.t("read_only"))
            Button { PlaybackSettings.open(model) } label: { ClassicIcon(kind: .gear, size: 24) }
                .buttonStyle(.plain).help(model.t("settings")).accessibilityLabel(model.t("settings"))
            LanguageMenu()
        }.padding(.horizontal, 7).padding(.vertical, 3).classicToolbar()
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
                            ClassicIcon(kind: section.glyph, size: 30)
                            Text(model.decorative(section.key)).lineLimit(1)
                            Spacer()
                        }.padding(.horizontal, 6).padding(.vertical, 3)
                        .foregroundStyle(model.section == section ? xpBlue : xpInk)
                        .background(model.section == section ? .white : .white.opacity(0.35))
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("workspace-" + section.key)
                        .accessibilityAddTraits(model.section == section ? .isSelected : [])
                }
            }.overlay(Rectangle().stroke(.white, lineWidth: 1))
            if model.section == .results && model.job?.isCatalog != true {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ExistingFilter.allCases) { filter in FilterRow(filter: filter) }
                }.background(.white.opacity(0.8)).overlay(Rectangle().stroke(.white, lineWidth: 1))
                Toggle(isOn: $model.hideThumbnails) { Image(systemName: "photo.stack").font(.system(size: 17)) }
                    .toggleStyle(XPCheckStyle()).help(model.t("thumbnails")).accessibilityLabel(model.t("thumbnails"))
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.fill").foregroundStyle(xpGold)
                Text(model.job?.source.name ?? model.source?.name ?? model.t("source")).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("workspace-source")
            }.font(.custom(model.language.fontName, size: 12)).help(model.job?.source.name ?? model.t("tip_source"))
        }.padding(8)
        .background(LinearGradient(colors: [Color(red: 0.86, green: 0.89, blue: 0.96), Color(red: 0.69, green: 0.77, blue: 0.91)], startPoint: .top, endPoint: .bottom)).classicTexture()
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
            }.padding(.horizontal, 6).padding(.vertical, 6).background(model.existingFilter == filter ? xpBlue.opacity(0.12) : .clear)
        }.buttonStyle(.plain).font(.custom(model.language.fontName, size: 12))
            .help(model.t(filter == .existing ? "tip_existing" : filter == .unmatched ? "tip_unmatched" : filter == .pending ? "tip_pending" : "tip_exclude"))
    }
}

private struct ScanView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sourceBox
                    if model.job == nil || model.job?.isCatalog == true { recordLocation }
                    HStack(spacing: 22) {
                        Toggle(isOn: $model.photos) { Label(model.t("photo"), systemImage: "photo.fill") }
                        Toggle(isOn: $model.videos) { Label(model.t("video"), systemImage: "film.fill") }
                        Toggle(isOn: $model.keepBroken) { Image(systemName: "puzzlepiece.extension") }
                            .help(model.t("tip_broken")).accessibilityLabel(model.t("keep_broken"))
                    }.toggleStyle(XPCheckStyle()).disabled(model.busy || model.job != nil)
                    HStack {
                        Spacer()
                        if model.state?.phase == .scanning || model.state?.phase == .preparing {
                            Button(action: model.pause) { Label(model.t("pause"), systemImage: "pause.fill") }.buttonStyle(XPButtonStyle())
                        } else if let job = model.job, !job.isCatalog {
                            Button(action: model.newScan) { Label(model.t("new_scan"), systemImage: "externaldrive") }
                                .buttonStyle(XPButtonStyle()).disabled(model.busy || model.demoMode)
                        } else if let job = model.job, job.isCatalog, model.state?.phase == .completed {
                            Button { model.section = .candidates } label: { Label(model.t("recoverable_media"), systemImage: "arrow.down.to.line") }
                                .buttonStyle(XPButtonStyle())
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

    private var recordLocation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.t("scan_records_location")).foregroundStyle(xpBlue)
            let folder = model.job?.jobURL ?? model.recordDestination
            HStack(spacing: 8) {
                Button {
                    if let job = model.job { NSWorkspace.shared.open(job.jobURL) }
                    else { XPFilePicker.open(.scanRecords, model: model) }
                } label: {
                    HStack(spacing: 9) {
                        ClassicIcon(kind: .folder, size: 23)
                        Text(folder?.lastPathComponent ?? model.t("scan_records_local")).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Image(systemName: model.job == nil ? "ellipsis" : "arrow.up.right.square")
                    }.frame(minHeight: 25).contentShape(Rectangle())
                }.buttonStyle(XPButtonStyle()).disabled(model.demoMode || (model.job == nil && model.busy))
                    .help(folder?.path ?? model.t("tip_scan_records_location"))
                    .accessibilityLabel(model.t("scan_records_location"))
                    .accessibilityIdentifier("scan-records-location")
                if model.job == nil && model.recordDestination != nil {
                    Button {
                        do { try model.chooseRecordDestination(nil) }
                        catch { model.error = error.localizedDescription }
                    } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(XPButtonStyle()).disabled(model.busy)
                        .help(model.t("scan_records_local")).accessibilityLabel(model.t("scan_records_local"))
                }
            }
        }
    }

    private var sourceBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(model.t("source")).foregroundStyle(xpBlue)
                Spacer()
                Button(action: model.refreshDisks) { Image(systemName: "arrow.clockwise") }
                    .disabled(model.demoMode || model.refreshing)
                    .help(model.t("refresh_disks")).accessibilityLabel(model.t("refresh_disks"))
                    .accessibilityIdentifier("source-refresh")
                Button { XPFilePicker.open(.image, model: model) } label: { Image(systemName: "doc.badge.plus") }
                    .help(model.t("tip_image")).accessibilityLabel(model.t("image")).accessibilityIdentifier("picker-open-image")
            }.buttonStyle(.plain)
            if model.disks.isEmpty && model.imageSource == nil {
                Label(model.t(model.refreshing ? "finding_disks" : "no_drives"), systemImage: "externaldrive")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 10)], alignment: .leading, spacing: 9) {
                ForEach(model.disks, id: \.device) { disk in
                    let selected = model.selectedDiskID == disk.id
                    let mounted = disk.volumes.contains { $0.mountPoint != nil }
                    let mountStatus = model.t(mounted ? "disk_mounted" : "disk_unmounted")
                    Button { model.chooseDisk(disk) } label: {
                        HStack(spacing: 10) {
                            ClassicIcon(kind: .computer, size: 40)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(disk.name).lineLimit(1).truncationMode(.middle)
                                HStack(spacing: 5) {
                                    if let session = model.workspace?.session(for: RecoverySource(disk: disk)), session.job != nil {
                                        DiskStatus(session: session)
                                    } else {
                                        Text(formattedBytes(disk.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    Image(systemName: mounted ? "circle.fill" : "circle")
                                        .font(.system(size: 6)).foregroundStyle(mounted ? xpGreen : .secondary)
                                        .help(mountStatus).accessibilityHidden(true)
                                }.lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(xpBlue)
                        }.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(XPButtonStyle(selected: selected))
                        .help(disk.name + " · " + mountStatus)
                        .accessibilityLabel(disk.name).accessibilityValue(mountStatus)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("source-disk-" + disk.device)
                }
            }
            if let source = model.imageSource { Label(source.name, systemImage: "doc.zipper").lineLimit(1) }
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
                        .accessibilityLabel(model.t("scan")).accessibilityIdentifier("scan-progress")
                    Text(state.fraction.formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit().frame(width: 53, alignment: .trailing)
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
            HStack(spacing: 8) {
                ForEach([MediaKind.all, .photo, .video, .fragment], id: \.self) { kind in
                    Button { model.mediaFilter = kind } label: {
                        ClassicIcon(kind: kind == .all ? .folder : kind == .photo ? .photo : kind == .video ? .film : .copy, size: 22)
                    }.buttonStyle(XPButtonStyle(selected: model.mediaFilter == kind)).help(model.t(kind == .all ? "all" : kind == .photo ? "photo" : kind == .video ? "video" : "fragments")).accessibilityLabel(model.t(kind == .all ? "all" : kind == .photo ? "photo" : kind == .video ? "video" : "fragments"))
                }
                Button { model.favoritesOnly.toggle() } label: {
                    Image(systemName: model.favoritesOnly ? "star.fill" : "star").frame(width: 20, height: 18)
                        .foregroundStyle(model.favoritesOnly ? xpGold : xpInk)
                }.buttonStyle(XPButtonStyle(selected: model.favoritesOnly))
                    .help(model.t("favorites_only")).accessibilityLabel(model.t("favorites_only"))
                    .accessibilityAddTraits(model.favoritesOnly ? .isSelected : []).accessibilityIdentifier("gallery-favorites")
                Button { DuplicatePanel.open(model) } label: { Image(systemName:"square.on.square").frame(width:20,height:18) }
                    .buttonStyle(XPButtonStyle()).disabled(model.job == nil || model.demoMode)
                    .help(model.t("dupe_title")).accessibilityLabel(model.t("dupe_title")).accessibilityIdentifier("gallery-duplicates")
                Spacer()
                MediaYearMenu()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(model.t("search"), text: $model.search).textFieldStyle(.plain)
                }.padding(7).frame(width: 200).background(.white).overlay(Rectangle().stroke(xpEdge.opacity(0.6)))
            }.padding(.horizontal, 8).padding(.vertical, 4).classicToolbar()
            if model.filteredItems.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: model.indexing || model.resultsUpdating ? "hourglass" : model.favoritesOnly ? "star" : "photo.on.rectangle.angled").font(.system(size: 50, weight: .light)).foregroundStyle(xpBlue.opacity(0.55))
                    Text(model.t(model.indexing || model.resultsUpdating ? "indexing" : "empty")).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 10)], spacing: 12) {
                                ForEach(model.filteredItems.prefix(model.limit)) { item in MediaTile(item: item) }
                            }.padding(10)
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
            .popover(isPresented: $model.yearRangeEditor) {
                VStack(spacing: 0) {
                    XPPanelHeader(title: model.t("year_range"), icon: "calendar", closeLabel: model.t("close")) { model.yearRangeEditor = false }
                    MediaYearRangeEditor().environmentObject(model)
                }.frame(width: 275).background(xpCream).xpWindowBorder().presentationBackground(xpCream)
            }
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
                Toggle(model.t("include_unknown_dates"), isOn: $model.includeUnknownDates).toggleStyle(XPCheckStyle())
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
    func image(for item: RecoveredMedia, cachedOnly: Bool = false) async -> NSImage? {
        let key = "\(item.url.path):\(item.size):\(item.modified.timeIntervalSince1970)" as NSString
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: key) { return cached }
        if cachedOnly { return nil }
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

@MainActor final class TilePreview: ObservableObject {
    @Published var thumbnail: NSImage?
    @Published var loaded = false
    private var generation = UUID()
    func load(_ item: RecoveredMedia, cachedOnly: Bool = false) async {
        let token = UUID(); generation = token
        let image = await ThumbnailCache.shared.image(for: item, cachedOnly: cachedOnly)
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
        VStack(spacing: 3) {
            Button { model.openMedia(item) } label: {
                ZStack(alignment: .bottomTrailing) {
                    Rectangle().fill(Color(red: 0.94, green: 0.95, blue: 0.96))
                    if let thumbnail = preview.thumbnail {
                        GeometryReader { geometry in Image(nsImage: thumbnail).resizable().scaledToFit().frame(width: geometry.size.width, height: geometry.size.height) }
                    } else {
                        ClassicIcon(kind: item.isVideoFile ? .film : .photo, size: 36)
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
                Text(item.name).lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        MediaFileHandle(file: { item }, toolTip: model.t("drag_to_copy") + " · ⌘C", highlightsFocus: true)
                            .accessibilityHidden(true)
                    }
                ClassicIcon(kind: .star, size: 13).opacity(model.favorites.contains(item.id) ? 1 : 0)
            }.font(.custom(model.language.fontName, size: 12))
            HStack(spacing: 7) { Text(model.mediaDate(for: item) ?? item.url.pathExtension.uppercased()); Text(formattedBytes(item.size)) }.font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).help(model.t("tip_media_date"))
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
    @Published var photoZoomStep = 0
    @Published var photoPercent: Int?
    private var detailImageLoaded = false
    @Published var inspection: (item: RecoveredMedia, details: MediaDetails)?
    @Published var image: NSImage?
    @Published var player: AVPlayer?
    @Published var loading = true
    @Published var failureKey: String?
    @Published var excerptStart: Int?
    private var prepared: PreparedVideo?
    private var retry: Task<Void, Never>?
    private var observation: NSKeyValueObservation?
    private var playbackFailure: AnyCancellable?
    private var generation = UUID()
    private var playWhenReady = false
    private var positioningVideo = false

    func loadDetailImage(_ media: RecoveredMedia) async {
        guard !detailImageLoaded, let image, max(image.size.width, image.size.height) >= 2400 else { return }
        let token = generation
        if let decoded = await PhotoRenderer.shared.thumbnail(for: media, maxPixelSize: 4096),
           token == generation, !Task.isCancelled {
            self.image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            detailImageLoaded = true
        }
    }

    func load(_ media: RecoveredMedia) async {
        stop()
        let token = generation
        loading = true; failureKey = nil; photoZoomStep = 0; photoPercent = nil; detailImageLoaded = false; inspection = nil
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
            prepared = video; excerptStart = video.proxy?.excerptStart
            let item = AVPlayerItem(asset: video.asset)
            player = AVPlayer(playerItem: item)
            observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, let player = self.player, player.currentItem === item else { return }
                    if item.status == .readyToPlay && self.loading && !self.positioningVideo {
                        self.positioningVideo = true
                        if let start = self.prepared?.initialTime, start > .zero {
                            _ = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                        guard self.generation == token, self.player === player, player.currentItem === item else { return }
                        self.positioningVideo = false
                        self.loading = false
                        if self.playWhenReady {
                            self.playWhenReady = false
                            player.play()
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
        prepared = nil; excerptStart = nil; positioningVideo = false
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
        XPWindowAppearance.apply(to: window)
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
    @StateObject private var owner = XPWindowReference()
    private func edge(_ direction: ResizeEdges) -> PreviewResizeHandle {
        PreviewResizeHandle(edge: direction, label: model.t("resize_window"))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                HStack(spacing: 8) {
                    ClassicIcon(kind: item.isVideoFile ? .film : .photo, size: 20)
                    Text(item.name).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("browser-filename")
                }
                .overlay {
                    MediaFileHandle(file: { document.isOpen ? document.cursor.current : nil }, toolTip: model.t("drag_to_copy"), previewShortcut: true)
                        .accessibilityHidden(true)
                }
                Spacer().frame(minWidth: 10, minHeight: 24).overlay { PreviewTitleDrag() }
                Button { session.showsVision.toggle() } label: {
                    ClassicIcon(kind: .tag, size: 21).frame(width: 24, height: 22)
                }.help(model.t("local_vision")).accessibilityLabel(model.t("local_vision")).accessibilityIdentifier("browser-vision")
                    .popover(isPresented: $session.showsVision) {
                        VStack(spacing: 0) {
                            XPPanelHeader(title: model.t("local_vision"), icon: "tag", closeLabel: model.t("close")) { session.showsVision = false }
                            VisionPanel(item: item, document: document).id(item).environmentObject(model)
                        }.frame(width: 336).background(xpCream).xpWindowBorder().presentationBackground(xpCream)
                    }
                XPWindowButton(symbol: "minus", label: model.t("minimize")) { owner.window?.miniaturize(nil) }
                    .accessibilityIdentifier("browser-minimize")
                XPWindowButton(symbol: "square", label: model.t("maximize"), action: zoom)
                    .accessibilityIdentifier("browser-zoom")
                XPWindowButton(symbol: "xmark", label: model.t("close"), red: true) { model.closePreview(document) }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("browser-close")
            }.buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(.white)
                .padding(.horizontal, 9).frame(height: 37).background(xpTitleGradient).classicTexture()
                .background(XPWindowAnchor(reference: owner))
            previewMenus
            tools
            GeometryReader { viewport in
              HStack(spacing: 0) {
                ZStack {
                    Color.black
                    if session.failureKey == nil {
                        if let player = session.player { VideoSurface(player: player) }
                        if let image = session.image {
                            ClassicPhotoViewport(image: image, item: item, step: session.photoZoomStep,
                                originalLongSide: photoLongSide,
                                dragHelp: model.t(session.photoZoomStep > 0 ? "tip_pan_photo" : "drag_to_copy")) { value in
                                if session.photoPercent != value { session.photoPercent = value }
                            }
                        }
                    }
                    if session.loading { ProgressView().controlSize(.large).tint(.white) }
                    if let failureKey = session.failureKey {
                        Label(model.t(failureKey), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.white).help(model.t("tip_preview_unavailable"))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if session.showsInfo {
                    Divider()
                    MediaInspector(item: item, session: session).frame(width: min(226, viewport.size.width * 0.4))
                }
              }
            }
            if let player = session.player {
                VideoPlaybackBar(player: player, language: model.language, sourceOffset: session.excerptStart ?? 0)
                    .id(ObjectIdentifier(player)).disabled(session.loading)
                Divider()
            }
            HStack(spacing: 7) {
                let cursor = document.cursor
                Text("\(cursor.position + 1) / \(cursor.offsets.count)").accessibilityIdentifier("browser-position")
                Divider()
                Text(formattedBytes(item.size))
                Text(item.url.pathExtension.uppercased())
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        if let pixels = details.pixels { Divider(); Text(pixels) }
                        if let date = details.date { Divider(); Text(model.t(details.dateLabel) + " " + date) }
                        else if item.modified != .distantPast {
                            Divider(); Text(model.t("modified_date") + " " + item.modified.formatted(.iso8601.year().month().day()))
                        }
                    }.fixedSize()
                    EmptyView()
                }
                Spacer(minLength: 0)
                if session.excerptStart != nil {
                    Text(model.t("preview_excerpt")).help(model.t("preview_excerpt") + " (≤ 20 s)")
                }
                if item.kind == .photo, let percent = session.photoPercent {
                    Text("\(percent)%").accessibilityIdentifier("photo-zoom-percent")
                }
                PreviewResizeHandle(edge: .corner, label: model.t("resize_window")).frame(width: 16, height: 16)
            }.font(.system(size: 11, design: .monospaced)).lineLimit(1).padding(.horizontal, 8).frame(height: 23)
                .background(xpCream).overlay(alignment: .top) { Divider() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(Rectangle().stroke(xpBlue, lineWidth: 2).allowsHitTesting(false))
            .overlay(alignment: .leading) { edge(.left).frame(width: 5).frame(maxHeight: .infinity) }
            .overlay(alignment: .trailing) { edge(.right).frame(width: 5).frame(maxHeight: .infinity) }
            .overlay(alignment: .top) { edge(.top).frame(height: 5).frame(maxWidth: .infinity) }
            .overlay(alignment: .bottom) { edge(.bottom).frame(height: 5).frame(maxWidth: .infinity) }
            .task(id: item) { await session.load(item) }
            .task(id: item) {
                let value = await MediaDetails.read(item, photo: model.photoCatalog.facts(for: item), video: model.videoCatalog.facts(for: item))
                guard !Task.isCancelled else { return }
                session.inspection = (item, value)
            }
            .task(id: session.photoZoomStep > 0 ? item : nil) {
                if session.photoZoomStep > 0 { await session.loadDetailImage(item) }
            }
            .onDisappear { session.stop() }
    }
    private var details: MediaDetails {
        if let inspected = session.inspection, inspected.item == item { return inspected.details }
        return MediaDetails(photo: model.photoCatalog.facts(for: item), video: model.videoCatalog.facts(for: item))
    }
    private var photoLongSide: Int? {
        if let facts = model.photoCatalog.facts(for: item), max(facts.width, facts.height) > 0 { return max(facts.width, facts.height) }
        return details.longSide
    }
    private func changePhotoZoom(_ delta: Int) { session.photoZoomStep = min(6, max(-4, session.photoZoomStep + delta)) }
    private func menuFace<Items: View>(_ key: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        ClassicMenu(title: model.t(key)) {
            Text(model.t(key)).font(.custom(model.language.fontName, size: 12)).foregroundStyle(xpInk)
                .padding(.horizontal, 3).frame(height: 20)
        } items: { items() }
    }
    private var previewMenus: some View {
        HStack(spacing: 12) {
            menuFace("file_menu") {
                Button(model.t("copy_file")) { MediaTransfer.copyFile(item) }
                Button(model.t("reveal")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Divider()
                Button(model.t("close")) { model.closePreview(document) }
            }
            menuFace("view_menu") {
                if item.kind == .photo {
                    Button(model.t("photo_zoom_in")) { changePhotoZoom(1) }
                    Button(model.t("photo_zoom_out")) { changePhotoZoom(-1) }
                    Button(model.t("photo_fit")) { session.photoZoomStep = 0 }
                    Divider()
                }
                Button(model.t("file_info")) { session.showsInfo.toggle() }
                Button(model.t("maximize"), action: zoom)
            }
            menuFace("help_menu") { Button(model.t("feature_manual")) { FeatureManualWindow.open(model) } }
            Spacer()
        }.font(.system(size: 12)).menuStyle(.borderlessButton).menuIndicator(.hidden)
            .padding(.horizontal, 8).frame(height: 21).background(xpCream).classicTexture()
    }
    private func tool(_ glyph: ClassicGlyph, _ title: String, _ identifier: String, selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ClassicIcon(kind: glyph, size: 22).frame(width: 26, height: 24)
                .background(selected ? xpBlue.opacity(0.15) : .clear)
                .overlay(Rectangle().strokeBorder(selected ? xpBlue.opacity(0.6) : .clear))
        }.buttonStyle(.plain).help(model.t(title)).accessibilityLabel(model.t(title)).accessibilityIdentifier(identifier)
    }
    private var tools: some View {
        let favorite = model.favorites.contains(item.id)
        return HStack(spacing: 2) {
            tool(.previous, "previous_media", "browser-previous") { model.movePreview(by: -1, in: document) }
                .disabled(!document.cursor.hasPrevious)
            tool(.next, "next_media", "browser-next") { model.movePreview(by: 1, in: document) }
                .disabled(!document.cursor.hasNext)
            if item.kind == .photo {
                Divider().frame(height: 18)
                tool(.magnifyIn, "photo_zoom_in", "photo-zoom-in") { changePhotoZoom(1) }.disabled(session.image == nil || session.photoZoomStep == 6)
                tool(.magnifyOut, "photo_zoom_out", "photo-zoom-out") { changePhotoZoom(-1) }.disabled(session.image == nil || session.photoZoomStep == -4)
                tool(.fit, "photo_fit", "photo-fit") { session.photoZoomStep = 0 }.disabled(session.image == nil)
            }
            Divider().frame(height: 18)
            tool(.copy, "copy_file", "browser-copy") { MediaTransfer.copyFile(item) }
            tool(.star, favorite ? "favorite_remove" : "favorite_add", "browser-favorite", selected: favorite) { model.toggleFavorite(item) }
            tool(.info, "file_info", "browser-info", selected: session.showsInfo) { session.showsInfo.toggle() }
            tool(.folder, "reveal", "browser-reveal") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Spacer(minLength: 1)
        }.padding(.horizontal, 5).frame(height: 29).classicToolbar()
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
                            ClassicIcon(kind: .computer, size: 34)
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
                    }.buttonStyle(.plain).help(job.jobPath).accessibilityIdentifier("history-job-" + job.id)
                    Divider()
                }
                if model.loadingHistory && model.recentJobs.isEmpty { ProgressView().controlSize(.small).padding(40) }
                else if model.recentJobs.isEmpty { Image(systemName: "clock.arrow.circlepath").font(.system(size: 48, weight: .light)).foregroundStyle(xpEdge).padding(80) }
            }
        }
    }
}

private struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 12) {
            XPActionMenu(title: model.t("start_menu"), above: true) {
                HStack(spacing: 4) {
                    ClassicIcon(kind: .computer, size: 23)
                    Text(model.t("start_menu")).font(.system(size: 14, weight: .bold))
                }.foregroundStyle(.white).padding(.horizontal, 9).frame(height: 27)
                    .background(LinearGradient(colors: [Color(red: 0.55, green: 0.76, blue: 0.31), xpGreen, Color(red: 0.20, green: 0.49, blue: 0.16)], startPoint: .top, endPoint: .bottom))
            } options: {
                [XPMenuOption(name: model.t("chat_title"), icon: "bubble.left.and.bubble.right", enabled: !model.demoMode) { LocalMediaChat.open(model) },
                 XPMenuOption(name: model.t("new_scan"), separatorBefore: true, action: model.newScan),
                 XPMenuOption(name: model.t("open_job")) { XPFilePicker.open(.job, model: model) },
                 XPMenuOption(name: model.t("new_gallery_window"), enabled: model.job != nil) { GalleryWindow.open(model) },
                 XPMenuOption(name: model.t("settings"), separatorBefore: true) { PlaybackSettings.open(model) },
                 XPMenuOption(name: model.t("feature_manual")) { FeatureManualWindow.open(model) }]
            }.fixedSize().accessibilityIdentifier("xp-start-menu")
            ClassicIcon(kind: model.state?.phase == .paused ? .pause : .drive, size: 18)
            Text(model.section == .current ? model.t("current_media") : model.phaseTitle).lineLimit(1)
            if model.section != .current {
                Divider().frame(height: 15)
                Text((model.job?.isCatalog == true ? (model.state?.found ?? 0) : model.filteredItems.count).formatted())
            }
            Spacer()
            if model.section != .current && model.job?.isCatalog != true {
                Text(formattedBytes(model.index.bytes)).monospacedDigit()
            }
            Divider().frame(height: 15)
            Text(model.t("read_only")).help(model.t("tip_source"))
        }.font(.custom(model.language.fontName, size: 12)).foregroundStyle(.white)
        .padding(.trailing, 10).frame(height: 28).background(xpTitleGradient).classicTexture()
    }
}
