import Foundation
import Darwin

enum ExistingFilter: String, CaseIterable, Identifiable {
    case exclude, all, unmatched, existing, pending
    var id: String { rawValue }
    var key: String { "filter_" + rawValue }
}

struct FileComparison: Decodable {
    var size: Int64
    var modified: Double
    var status: String
    var original: String
    var reason: String
    func valid(for item: RecoveredMedia) -> Bool {
        size == item.size && abs(modified - item.modified.timeIntervalSince1970) < 0.002
    }
}

struct ComparisonSnapshot: Decodable {
    var phase: String
    var message: String
    var pid: Int32
    var updated: Double
    var sourceCount: Int
    var sourceErrors: Int
    var readErrors: Int
    var catalogComplete: Bool
    var bytesRead: Int64
    var total: Int
    var checked: Int
    var existing: Int
    var unmatched: Int
    var pending: Int
    var files: [String: FileComparison]
    var sourceMapped: Int? = nil
    var sourceMappingErrors: Int? = nil
    var embeddedChecked: Int? = nil
    var embeddedTotal: Int? = nil
    var embeddedExisting: Int? = nil

    func record(for item: RecoveredMedia) -> FileComparison? {
        guard let result = files[item.id], result.valid(for: item) else { return nil }
        return result
    }
}

enum ComparisonFiles {
    struct Stamp: Equatable {
        let size: Int
        let modified: Date
    }
    static func stamp(_ job: URL) -> Stamp? {
        guard let values = try? job.appendingPathComponent("現有檔案比對.json").resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        return Stamp(size: size, modified: modified)
    }
    static func running(_ job: URL) -> Bool {
        let fd = open(job.appendingPathComponent("現有檔案比對.lock").path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
        return errno == EWOULDBLOCK
    }
    static func read(_ job: URL) -> ComparisonSnapshot? {
        guard let data = try? Data(contentsOf: job.appendingPathComponent("現有檔案比對.json")) else { return nil }
        return try? JSONDecoder().decode(ComparisonSnapshot.self, from: data)
    }
    static func stop(_ job: URL) throws {
        try Data("stop\n".utf8).write(to: job.appendingPathComponent("停止檔案比對"), options: .atomic)
    }
    static func waitUntilStopped(_ job: URL) -> Bool {
        let deadline = Date().addingTimeInterval(25)
        while running(job) && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        return !running(job)
    }
}
