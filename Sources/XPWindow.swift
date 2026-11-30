// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

let xpTitleGradient = LinearGradient(stops: [
    .init(color: Color(red: 0.30, green: 0.62, blue: 1), location: 0),
    .init(color: xpBlue, location: 0.22),
    .init(color: Color(red: 0.02, green: 0.33, blue: 0.87), location: 0.84),
    .init(color: xpBlue, location: 1)
], startPoint: .top, endPoint: .bottom)

@MainActor enum XPWindowAppearance {
    static func apply(to window: NSWindow) {
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.tabbingMode = .disallowed
        window.backgroundColor = NSColor(xpCream)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
    }
}

@MainActor final class XPWindowReference: ObservableObject {
    weak var window: NSWindow?
}

class XPNavigableWindow: NSWindow {
    var navigate: ((Int) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if event.type == .keyDown, modifiers.isEmpty, !(firstResponder is NSTextView), let navigate,
           let key = event.charactersIgnoringModifiers?.unicodeScalars.first?.value {
            if key == UInt32(NSLeftArrowFunctionKey) { navigate(-1); return }
            if key == UInt32(NSRightArrowFunctionKey) { navigate(1); return }
        }
        super.sendEvent(event)
    }
}

struct XPWindowAnchor: NSViewRepresentable {
    let reference: XPWindowReference
    final class Anchor: NSView {
        weak var reference: XPWindowReference?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor { let v = Anchor(); v.reference = reference; return v }
    func updateNSView(_ v: Anchor, context: Context) { v.reference = reference; reference.window = v.window }
}

struct XPWindowButton: View {
    let symbol: String
    let label: String
    var red = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white).frame(width: 24, height: 23)
                .background(LinearGradient(colors: red
                    ? [Color(red: 1, green: 0.60, blue: 0.42), Color(red: 0.77, green: 0.15, blue: 0.09)]
                    : [.white.opacity(0.48), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.white.opacity(0.9)))
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct XPTitleBar: View {
    let title: String
    let language: InterfaceLanguage
    var icon: String? = nil
    var showsDemo = false
    @StateObject private var owner = XPWindowReference()
    private func t(_ key: String) -> String { I18n.text(key, language: language) }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 8) {
                if let icon { ClassicIcon(kind: icon == "gearshape" ? .gear : icon == "book" ? .book : icon == "folder" ? .folder : icon == "opticaldisc" ? .drive : .photo, size: 22) } else { DriveLogo().frame(width: 26, height: 26) }
                Text(title).font(.custom(language.fontName, size: 16).weight(.bold)).lineLimit(1).truncationMode(.middle)
                    .shadow(color: .black.opacity(0.5), radius: 0, x: 1, y: 1)
                if showsDemo { Text("DEMO").font(.system(size: 11, weight: .bold, design: .monospaced)) }
                Spacer(minLength: 0)
            }.overlay { PreviewTitleDrag().accessibilityHidden(true) }
            XPWindowButton(symbol: "minus", label: t("minimize")) { owner.window?.miniaturize(nil) }
                .accessibilityIdentifier("xp-window-minimize")
            XPWindowButton(symbol: "square", label: t("maximize")) { owner.window?.zoom(nil) }
                .accessibilityIdentifier("xp-window-zoom")
            XPWindowButton(symbol: "xmark", label: t("close"), red: true) { owner.window?.performClose(nil) }
                .accessibilityIdentifier("xp-window-close")
        }
        .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 35)
        .background(xpTitleGradient).classicTexture().background(XPWindowAnchor(reference: owner))
    }
}

struct XPPanelHeader: View {
    let title: String
    let icon: String
    let closeLabel: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1)
            Spacer()
            XPWindowButton(symbol: "xmark", label: closeLabel, red: true, action: close).accessibilityIdentifier("xp-panel-close")
        }.foregroundStyle(.white).padding(.horizontal, 6).frame(height: 30).background(xpTitleGradient)
    }
}

extension View {
    func xpWindowBorder() -> some View { overlay(Rectangle().strokeBorder(xpBlue, lineWidth: 2).allowsHitTesting(false)) }
}

@MainActor private struct XPUtilityContent<Content: View>: View {
    @ObservedObject var model: AppModel
    let titleKey: String
    let icon: String
    let content: Content

    var body: some View {
        VStack(spacing: 0) {
            XPTitleBar(title: model.t(titleKey), language: model.language, icon: icon)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(xpInk).tint(xpBlue).background(xpCream).xpWindowBorder()
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
        .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
    }
}

@MainActor final class XPUtilityWindow: NSObject, NSWindowDelegate {
    private static var controllers: [String: XPUtilityWindow] = [:]
    private let id: String
    private let window: XPNavigableWindow
    private let host: NSHostingView<AnyView>
    private weak var model: AppModel?
    private var closeAction: (() -> Void)?

    @discardableResult
    static func open<Content: View>(_ id: String, model: AppModel, titleKey: String, icon: String, size: NSSize,
                                    minimum: NSSize, navigate: ((Int) -> Void)? = nil, onClose: (() -> Void)? = nil,
                                    @ViewBuilder content: () -> Content) -> NSWindow {
        let panel: XPUtilityWindow
        if let existing = controllers[id] { panel = existing }
        else {
            panel = XPUtilityWindow(id: id, size: size, minimum: minimum)
            controllers[id] = panel
        }
        if panel.model !== model {
            panel.model = model
            panel.host.rootView = AnyView(XPUtilityContent(model: model, titleKey: titleKey, icon: icon, content: content()))
        }
        panel.closeAction = onClose
        panel.window.navigate = navigate
        panel.window.title = model.t(titleKey)
        if panel.window.isMiniaturized { panel.window.deminiaturize(nil) }
        panel.window.makeKeyAndOrderFront(nil)
        return panel.window
    }
    static func close(_ id: String) { controllers[id]?.window.close() }
    @discardableResult
    static func raise(_ id: String) -> Bool {
        guard let window = controllers[id]?.window else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
    private init(id: String, size: NSSize, minimum: NSSize) {
        self.id = id
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        let width = min(size.width, area.width), height = min(size.height, area.height)
        let rect = NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        window = XPNavigableWindow(contentRect: NSRect(origin: .zero, size: rect.size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        host = NSHostingView(rootView: AnyView(EmptyView()))
        super.init()
        XPWindowAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.identifier = NSUserInterfaceItemIdentifier(id)
        let viewport = NSView(frame: NSRect(origin: .zero, size: rect.size))
        host.sizingOptions = []
        host.frame = viewport.bounds
        host.autoresizingMask = [.width, .height]
        viewport.addSubview(host)
        window.contentView = viewport
        window.minSize = NSSize(width: min(minimum.width, width), height: min(minimum.height, height))
        window.setFrame(rect, display: false)
        window.delegate = self
    }
    func windowWillClose(_ notification: Notification) {
        Self.controllers.removeValue(forKey: id)
        closeAction?()
    }
}

struct XPCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                ZStack {
                    Rectangle().fill(.white).border(Color(red: 0.40, green: 0.48, blue: 0.59))
                    if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(xpGreen) }
                }.frame(width: 14, height: 14)
                configuration.label
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: Binding(get: { configuration.isOn }, set: { configuration.isOn = $0 })) { configuration.label }
                    .toggleStyle(.checkbox)
            }
    }
}

struct XPMenuOption {
    let name: String
    var icon: String? = nil
    var checked = false
    var enabled = true
    var separatorBefore = false
    let action: () -> Void
}

@MainActor private final class XPMenuLocation: ObservableObject {
    weak var view: NSView?

    func show(_ options: [XPMenuOption], above: Bool) {
        guard let view, view.window != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for option in options {
            if option.separatorBefore { menu.addItem(.separator()) }
            let command = XPMenuCommand(option.action)
            let item = NSMenuItem(title: option.name, action: #selector(XPMenuCommand.choose(_:)), keyEquivalent: "")
            item.representedObject = command
            item.target = command
            item.state = option.checked ? .on : .off
            item.isEnabled = option.enabled
            if let icon = option.icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        let point = NSPoint(x: view.bounds.minX, y: above ? view.bounds.maxY + menu.size.height : view.bounds.minY)
        menu.popUp(positioning: nil, at: point, in: view)
    }
}

@MainActor private final class XPMenuCommand: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func choose(_ sender: NSMenuItem) { DispatchQueue.main.async(execute: action) }
}

private struct XPMenuAnchor: NSViewRepresentable {
    let location: XPMenuLocation
    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { location.view = view }
}

struct XPActionMenu<Face: View>: View {
    let title: String
    var above = false
    @ViewBuilder var face: () -> Face
    let options: () -> [XPMenuOption]
    @StateObject private var location = XPMenuLocation()

    var body: some View {
        Button {
            let items = options()
            DispatchQueue.main.async { location.show(items, above: above) }
        } label: { face().contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(title)
            .background(XPMenuAnchor(location: location))
    }
}

struct XPChoice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let choices: [Value]
    let title: (Value) -> String
    var body: some View {
        XPActionMenu(title: label) {
            HStack(spacing: 8) {
                Text(title(selection)).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(xpBlue)
                    .frame(width: 20, height: 20).background(LinearGradient(colors: [.white, xpBlue.opacity(0.18)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().strokeBorder(xpBlue.opacity(0.45)))
            }.padding(.leading, 7).padding(2).background(.white).overlay(Rectangle().strokeBorder(Color.gray))
        } options: {
            choices.map { option in XPMenuOption(name: title(option), checked: option == selection) { selection = option } }
        }.accessibilityValue(title(selection))
    }
}
