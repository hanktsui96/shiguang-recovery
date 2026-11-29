// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit
import Combine

enum PreviewWindowSize: String, CaseIterable {
    case standard, large, maximized
    static let preferenceKey = "previewWindowSize"
    var label: String { self == .maximized ? "maximize" : "window_size_" + rawValue }
    func initial(in screen: NSRect) -> NSSize {
        let base = MediaPreviewWindow.initial
        let width = self == .standard ? base.width : max(base.width, (screen.width * 0.80).rounded())
        let height = self == .standard ? base.height : max(base.height, (screen.height * 0.85).rounded())
        return NSSize(width: min(width, screen.width), height: min(height, screen.height))
    }
}

final class MediaPreviewWindow: NSWindow {
    static let minimum = NSSize(width: 310, height: 215)
    static let initial = NSSize(width: 860, height: 620)
    private var normalFrame: NSRect?
    private var expandedFrame: NSRect?

    private var dragStart: (point: NSPoint, frame: NSRect, edges: ResizeEdges)?

    private func border(at p: NSPoint) -> ResizeEdges {
        let b = NSRect(origin: .zero, size: frame.size)
        guard b.insetBy(dx: -1, dy: -1).contains(p) else { return [] }
        if p.x >= b.maxX - 32, p.y <= 32 { return .corner }
        var edges: ResizeEdges = []
        if p.x <= 6 { edges.insert(.left) }
        if p.x >= b.maxX - 6 { edges.insert(.right) }
        if p.y <= 6 { edges.insert(.bottom) }
        if p.y >= b.maxY - 6 { edges.insert(.top) }
        return edges
    }
    func beginResize(_ edges: ResizeEdges, event: NSEvent) {
        dragStart = (convertPoint(toScreen: event.locationInWindow), frame, edges)
    }
    private func resize(with event: NSEvent) {
        guard let dragStart, let screen else { return }
        let now = convertPoint(toScreen: event.locationInWindow)
        let dx = now.x - dragStart.point.x, dy = now.y - dragStart.point.y
        let a = screen.visibleFrame, old = dragStart.frame, edges = dragStart.edges
        var left = old.minX, right = old.maxX, bottom = old.minY, top = old.maxY
        if edges.contains(.left) { left = min(right - Self.minimum.width, max(a.minX, left + dx)) }
        if edges.contains(.right) { right = max(left + Self.minimum.width, min(a.maxX, right + dx)) }
        if edges.contains(.top) { top = max(bottom + Self.minimum.height, min(a.maxY, top + dy)) }
        if edges.contains(.bottom) { bottom = min(top - Self.minimum.height, max(a.minY, bottom + dy)) }
        setFrame(NSRect(x: left, y: bottom, width: right - left, height: top - bottom), display: true)
    }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let edges = border(at: event.locationInWindow)
            if !edges.isEmpty { beginResize(edges, event: event); return }
        case .leftMouseDragged where dragStart != nil:
            resize(with: event); return
        case .leftMouseUp where dragStart != nil:
            resize(with: event); dragStart = nil; return
        default: break
        }
        super.sendEvent(event)
    }

    func checkAfterMove() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(finishMove), object: nil)
        perform(#selector(finishMove), with: nil, afterDelay: 0.16, inModes: [.common])
    }
    @objc private func finishMove() {
        guard isVisible else { return }
        if NSEvent.pressedMouseButtons != 0 { checkAfterMove() }
        else { keepTitleVisible() }
    }
    func keepTitleVisible() {
        let title = NSRect(x: frame.midX - 75, y: frame.maxY - 45, width: 150, height: 45)
        if NSScreen.screens.contains(where: { screen in
            let visible = screen.visibleFrame.intersection(title)
            return visible.width >= 110 && visible.height >= 36
        }) { return }
        guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let x = min(max(frame.minX, area.minX), area.maxX - min(frame.width, area.width))
        let top = min(max(frame.maxY, area.minY + 50), area.maxY)
        setFrameTopLeftPoint(NSPoint(x: x, y: top))
    }

    func togglePreviewZoom() {
        guard let screen else { return }
        if let normalFrame, let expandedFrame, abs(frame.width - expandedFrame.width) < 2,
           abs(frame.height - expandedFrame.height) < 2 {
            setFrame(constrainFrameRect(normalFrame, to: screen), display: true)
            self.normalFrame = nil; self.expandedFrame = nil
        } else {
            normalFrame = frame
            setFrame(screen.visibleFrame.insetBy(dx: 4, dy: 4), display: true)
            expandedFrame = frame
        }
    }
    var sizeToRemember: NSSize {
        if let expandedFrame, let normalFrame, frame.size == expandedFrame.size { return normalFrame.size }
        return frame.size
    }
}

// AppKit owns the document window independently of the gallery's SwiftUI view.
@MainActor struct MediaPreviewPresenter: NSViewRepresentable {
    @ObservedObject var model: AppModel
    private static let controllers = NSMapTable<MediaDocument, Controller>.weakToStrongObjects()
    private static let requests = NSMapTable<AppModel, NSNumber>.weakToStrongObjects()
    private static var lastSize: NSSize?
    private static var lastPreference: PreviewWindowSize?

    static func recenter(_ model: AppModel) {
        if let controller = (NSApp.keyWindow as? MediaPreviewWindow)?.delegate as? Controller { controller.center() }
        else if let document = model.activeDocument { controllers.object(forKey: document)?.center() }
        else { (NSApp.orderedWindows.compactMap { ($0 as? MediaPreviewWindow)?.delegate as? Controller }.first)?.center() }
    }
    static func tile() {
        let windows = NSApp.orderedWindows.compactMap { $0 as? MediaPreviewWindow }
        guard let area = windows.first?.screen?.visibleFrame, windows.count > 1 else { return }
        let gap: CGFloat = 8
        let columns = min(max(1, Int(area.width / (MediaPreviewWindow.minimum.width + gap))),
                          Int(ceil(sqrt(Double(windows.count)))))
        let rows = min(max(1, Int(area.height / (MediaPreviewWindow.minimum.height + gap))),
                       (windows.count + columns - 1) / columns)
        let width = floor((area.width - gap * CGFloat(columns + 1)) / CGFloat(columns))
        let height = floor((area.height - gap * CGFloat(rows + 1)) / CGFloat(rows))
        for (i, window) in windows.enumerated() {
            let x = area.minX + gap + CGFloat(i % columns) * (width + gap)
            let y = area.maxY - gap - height - CGFloat(i / columns % rows) * (height + gap)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.setFrame(NSRect(x:x, y:y, width:width, height:height), display:true)
        }
    }
    private static func sync(_ model: AppModel, gallery: NSWindow) {
        let bringForward = requests.object(forKey: model)?.intValue != model.previewOpenRequest
        if bringForward { requests.setObject(NSNumber(value:model.previewOpenRequest), forKey:model) }
        let active = model.activeDocument
        for doc in model.previewDocuments {
            if let controller = controllers.object(forKey: doc) {
                if bringForward && active === doc { controller.bringForward() }
            } else {
                let controller = Controller()
                controllers.setObject(controller, forKey: doc)
                controller.show(doc, model: model, near: gallery)
            }
        }
    }

    final class Anchor: NSView {
        weak var model: AppModel?
        private var scheduled = false
        func update() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                if let window = self.window, let model = self.model { MediaPreviewPresenter.sync(model, gallery: window) }
            }
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update() }
    }

    @MainActor private final class Controller: NSObject, NSWindowDelegate {
        weak var model: AppModel?
        weak var gallery: NSWindow?
        var panel: MediaPreviewWindow?
        private var browserChanges: AnyCancellable?
        private var displaysChanged: AnyCancellable?
        private weak var document: MediaDocument?
        private var closed: AnyCancellable?

        func bringForward() {
            guard let panel else { return }
            panel.keepTitleVisible()
            if panel.isMiniaturized { panel.deminiaturize(nil) }
            panel.makeKeyAndOrderFront(nil)
        }
        func show(_ doc: MediaDocument, model next: AppModel, near gallery: NSWindow) {
            self.gallery = gallery; self.model = next; document = doc
            let item = doc.cursor.current
            let screen = (gallery.screen ?? NSScreen.main)?.visibleFrame ?? gallery.frame
            let preference = PreviewWindowSize(rawValue: UserDefaults.standard.string(forKey: PreviewWindowSize.preferenceKey) ?? "") ?? .large
            if preference != MediaPreviewPresenter.lastPreference {
                MediaPreviewPresenter.lastSize = nil; MediaPreviewPresenter.lastPreference = preference
            }
            let preferred = MediaPreviewPresenter.lastSize ?? preference.initial(in: screen)
            let size = NSSize(width: min(preferred.width, screen.width), height: min(preferred.height, screen.height))
            let window = MediaPreviewWindow(contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.tabbingMode = .disallowed
            window.title = item.name; window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = false
            window.collectionBehavior = [.fullScreenAuxiliary]
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
            let content = MediaBrowserContent(document: doc, zoom: { [weak window] in window?.togglePreviewZoom() })
                .environmentObject(next).foregroundStyle(xpInk).preferredColorScheme(.light)
                .ignoresSafeArea(.container, edges: .top)
            let host = NSHostingController(rootView: content)
            host.sizingOptions = []
            window.contentViewController = host
            window.contentMinSize = MediaPreviewWindow.minimum
            let openCount = NSApp.orderedWindows.compactMap { $0 as? MediaPreviewWindow }.count
            let stagger = CGFloat(openCount % 6) * 24
            let x = min(screen.maxX - size.width, screen.midX - size.width / 2 + stagger)
            let y = max(screen.minY, screen.midY - size.height / 2 - stagger)
            window.setFrame(NSRect(origin: NSPoint(x:x, y:y), size:size), display:false)
            window.delegate = self; panel = window
            NSApp.addWindowsItem(window, title: item.name, filename: false)
            browserChanges = doc.$cursor.receive(on: DispatchQueue.main).sink { [weak window] cursor in
                guard let window, window.title != cursor.current.name else { return }
                window.title = cursor.current.name
                NSApp.changeWindowsItem(window, title: cursor.current.name, filename: false)
            }
            closed = doc.$isOpen.receive(on: DispatchQueue.main).sink { [weak window] open in
                if !open { window?.close() }
            }
            displaysChanged = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .receive(on: DispatchQueue.main).sink { [weak window] _ in window?.keepTitleVisible() }
            if preference == .maximized { window.togglePreviewZoom() }
            window.makeKeyAndOrderFront(nil)
        }
        func center() {
            guard let panel, let screen = gallery?.screen ?? panel.screen ?? NSScreen.main else { return }
            if panel.isMiniaturized { panel.deminiaturize(nil) }
            let area = screen.visibleFrame
            let size = NSSize(width: min(panel.frame.width, area.width), height: min(panel.frame.height, area.height))
            panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), display: true)
            panel.makeKeyAndOrderFront(nil)
        }
        func windowDidBecomeKey(_ notification: Notification) {
            if let document { model?.focusPreview(document) }
        }
        func windowDidMove(_ notification: Notification) { panel?.checkAfterMove() }
        func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
            NSSize(width: max(MediaPreviewWindow.minimum.width, size.width), height: max(MediaPreviewWindow.minimum.height, size.height))
        }
        func windowWillClose(_ notification: Notification) {
            guard let window = notification.object as? MediaPreviewWindow, window === panel else { return }
            MediaPreviewPresenter.lastSize = window.sizeToRemember
            browserChanges = nil; closed = nil; displaysChanged = nil; panel = nil
            NSApp.removeWindowsItem(window)
            if let document {
                MediaPreviewPresenter.controllers.removeObject(forKey: document)
                model?.closePreview(document)
            }
            window.contentViewController = nil
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.model = model; view.update() }
}

struct PreviewTitleDrag: NSViewRepresentable {
    final class Surface: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
            (window as? MediaPreviewWindow)?.keepTitleVisible()
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {}
}

struct ResizeEdges: OptionSet, Sendable {
    let rawValue: UInt8
    static let left = Self(rawValue: 1)
    static let right = Self(rawValue: 2)
    static let top = Self(rawValue: 4)
    static let bottom = Self(rawValue: 8)
    static let corner: Self = [.bottom, .right]
}

struct PreviewResizeHandle: NSViewRepresentable {
    let edge: ResizeEdges
    let label: String
    final class Grip: NSView {
        var edge = ResizeEdges.corner

        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() {
            let cursor: NSCursor
            switch edge {
            case .left, .right: cursor = .resizeLeftRight
            case .top, .bottom: cursor = .resizeUpDown
            default:
                if #available(macOS 15, *) { cursor = .frameResize(position: .bottomRight, directions: .all) }
                else { cursor = .crosshair }
            }
            addCursorRect(bounds, cursor: cursor)
        }
        override func draw(_ dirtyRect: NSRect) {
            guard edge == .corner else { return }
            let lines = NSBezierPath()
            for length in [4, 8, 12] {
                lines.move(to: NSPoint(x: bounds.maxX - CGFloat(length), y: 2))
                lines.line(to: NSPoint(x: bounds.maxX - 2, y: CGFloat(length)))
            }
            NSColor.secondaryLabelColor.setStroke(); lines.stroke()
        }
        override func mouseDown(with event: NSEvent) {
            (window as? MediaPreviewWindow)?.beginResize(edge, event: event)
        }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) { view.edge = edge; view.toolTip = label }
}
