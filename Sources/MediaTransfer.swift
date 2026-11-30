// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MediaTransfer {
    static func pasteboardItem(for media: RecoveredMedia, includeImage: Bool) -> NSPasteboardItem? {
        guard media.isCurrentFile, FileManager.default.isReadableFile(atPath: media.url.path) else { return nil }
        let item = NSPasteboardItem()
        guard item.setString(media.url.absoluteString, forType: .fileURL) else { return nil }
        if includeImage, media.kind == .photo, (1...32 * 1024 * 1024).contains(media.size),
           let format = UTType(filenameExtension: media.url.pathExtension),
           [UTType.jpeg, .png, .gif, .tiff, .heic, .webP].contains(format) {
            item.setDataProvider(PhotoClipboardData(media), forTypes: [NSPasteboard.PasteboardType(format.identifier)])
        }
        return item
    }

    @discardableResult static func copy(_ media: RecoveredMedia, to board: NSPasteboard = .general) -> Bool {
        guard let item = pasteboardItem(for: media, includeImage: true) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }

    static func copyFile(_ media: RecoveredMedia) {
        if !copy(media) { NSSound.beep() }
    }
}

// Some chat editors request image bytes. Supply the original encoding only on demand.
private final class PhotoClipboardData: NSObject, NSPasteboardItemDataProvider {
    let media: RecoveredMedia
    init(_ media: RecoveredMedia) { self.media = media }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        let fd = open(media.url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, media.matchesFile(info),
              let data = try? handle.read(upToCount: Int(media.size)), data.count == Int(media.size),
              fstat(fd, &info) == 0, media.matchesFile(info) else { return }
        item.setData(data, forType: type)
    }
}

struct MediaFileHandle: NSViewRepresentable {
    let file: () -> RecoveredMedia?
    var toolTip: String?
    var highlightsFocus = false
    var previewShortcut = false
    var onClick: (() -> Void)?
    var onPan: ((CGSize) -> Void)?

    func makeNSView(context: Context) -> MediaDragView {
        let view = MediaDragView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: MediaDragView, context: Context) {
        view.file = file
        view.toolTip = toolTip
        view.highlightsFocus = highlightsFocus
        view.previewShortcut = previewShortcut
        view.onClick = onClick
        view.onPan = onPan
    }
}

final class MediaDragView: NSView, NSDraggingSource {
    var file: () -> RecoveredMedia? = { nil }
    var highlightsFocus = false
    var previewShortcut = false
    var onClick: (() -> Void)?
    var onPan: ((CGSize) -> Void)?
    private var mouseDownPoint: NSPoint?
    private var panPoint: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent {
            if event.type == .rightMouseDown || event.type == .rightMouseUp ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) { return nil }
        }
        return super.hitTest(point)
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func draw(_ dirtyRect: NSRect) {
        guard highlightsFocus, window?.firstResponder === self else { return }
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }

    @objc func copy(_ sender: Any?) {
        if let media = file() { MediaTransfer.copyFile(media) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
           let window, (event.window ?? NSApp.keyWindow) === window, window.firstResponder === self || previewShortcut,
           !(window.firstResponder is NSText) {
            copy(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if onPan != nil && !event.modifierFlags.contains(.option) { panPoint = event.locationInWindow }
        else { mouseDownPoint = event.locationInWindow }
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        let wasClick = mouseDownPoint != nil && bounds.contains(convert(event.locationInWindow, from: nil))
        mouseDownPoint = nil
        panPoint = nil
        if wasClick { onClick?() }
    }

    override func scrollWheel(with event: NSEvent) {
        if let onPan { onPan(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)) }
        else { super.scrollWheel(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        if let previous = panPoint {
            panPoint = point
            onPan?(CGSize(width: point.x - previous.x, height: previous.y - point.y))
            return
        }
        guard let start = mouseDownPoint, hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        mouseDownPoint = nil
        guard let item = file(), let payload = MediaTransfer.pasteboardItem(for: item, includeImage: false) else {
            NSSound.beep()
            return
        }
        let drag = NSDraggingItem(pasteboardWriter: payload)
        let here = convert(point, from: nil)
        let frame = NSRect(x: here.x - 24, y: here.y - 24, width: 48, height: 48)
        drag.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: item.url.path))
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
