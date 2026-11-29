import Foundation
import Combine
import ImageIO
import AppKit

enum SummerPhoto: Int, CaseIterable, Identifiable {
    case soda = 16, height = 17, lane = 18
    var id: Int { rawValue }
    var filename: String { String(format: "IMG_%04d.JPG", rawValue) }
    var captionKey: String {
        switch self {
        case .soda: return "summer_soda"
        case .height: return "summer_height"
        case .lane: return "summer_lane"
        }
    }
}

enum OpeningStage: Equatable {
    case doorway, room, booting, desktop, album, disk, searching, candidate, foundPhoto, restoredAlbum, reveal, failed
}

@MainActor
final class OpeningStory: ObservableObject {
    @Published private(set) var stage: OpeningStage = .doorway
    @Published private(set) var preview: SummerPhoto?
    @Published var startMenuOpen = false
    private(set) var recoveredImage: NSImage?

    func enterRoom() { if stage == .doorway { stage = .room } }
    func powerOn() { if stage == .room { stage = .booting } }
    func finishBoot() { if stage == .booting { stage = .desktop } }
    func openAlbum() { if stage == .desktop { stage = .album } }

    func open(_ photo: SummerPhoto) {
        guard stage == .album || stage == .restoredAlbum else { return }
        if photo == .height && stage == .album { stage = .disk }
        else { preview = photo }
    }

    func search() {
        guard stage == .disk || stage == .failed else { return }
        stage = .searching
    }

    func receive(_ bytes: Data) {
        guard stage == .searching else { return }
        guard let image = NSImage(data: bytes) else { searchFailed(); return }
        recoveredImage = image
        stage = .candidate
    }

    func searchFailed() { if stage == .searching { stage = .failed } }
    func inspect() { if stage == .candidate { stage = .foundPhoto } }
    func putBack() { if stage == .foundPhoto, recoveredImage != nil { stage = .restoredAlbum } }
    func finishAlbum() { if stage == .restoredAlbum { preview = nil; stage = .reveal } }

    func back() {
        if preview != nil { preview = nil; return }
        switch stage {
        case .album: stage = .desktop
        case .disk, .failed: stage = .album
        case .candidate: recoveredImage = nil; stage = .disk
        case .foundPhoto: stage = .candidate
        case .restoredAlbum: finishAlbum()
        default: break
        }
    }
}

enum OpeningDisk {
    /// The only input is the album image inside this app's resources.
    static func recover(in resources: URL) throws -> Data {
        let manager = FileManager.default
        let album = resources.appendingPathComponent("Opening")
        let source = try FileHandle(forReadingFrom: album.appendingPathComponent("summer.img"))
        defer { try? source.close() }
        let scratch = manager.temporaryDirectory.appendingPathComponent("Shiguang-Summer-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }

        try Task.checkCancellation()
        let engine = Process()
        engine.executableURL = resources.appendingPathComponent("engine/photorec")
        engine.currentDirectoryURL = scratch
        engine.arguments = ["/d", "recup_dir", "/cmd", "/dev/fd/0",
                            "partition_none,blocksize,512,fileopt,everything,disable,jpg,enable,wholespace,search"]
        var environment = ProcessInfo.processInfo.environment
        environment["SHIGUANG_UID"] = String(getuid())
        environment["SHIGUANG_GID"] = String(getgid())
        engine.environment = environment
        engine.standardInput = source
        let output = Pipe()
        engine.standardOutput = output
        engine.standardError = FileHandle.nullDevice
        try engine.run()
        let log = output.fileHandleForReading.readDataToEndOfFile()
        engine.waitUntilExit()
        try Task.checkCancellation()
        let complete = log.split(separator: 10).contains { line in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return false }
            return event["event"] as? String == "result" && event["ok"] as? Bool == true
        }
        guard engine.terminationStatus == 0, complete else { throw CocoaError(.fileReadCorruptFile) }

        let existing = try ["soda", "lane"].map { try Data(contentsOf: album.appendingPathComponent($0 + ".jpg")) }
        var missing: [Data] = []
        for item in MediaIndex.read(scratch).items where item.kind == .photo && !item.isThumbnail && !item.isBroken {
            let bytes = try Data(contentsOf: item.url)
            if !existing.contains(bytes) { missing.append(bytes) }
        }
        guard missing.count == 1, let photo = missing.first,
              let image = CGImageSourceCreateWithData(photo as CFData, nil),
              CGImageSourceGetStatus(image) == .statusComplete,
              CGImageSourceCreateImageAtIndex(image, 0, nil) != nil else { throw CocoaError(.fileReadCorruptFile) }
        return photo
    }
}
