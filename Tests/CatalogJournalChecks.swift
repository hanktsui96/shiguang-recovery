// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

@main enum CatalogJournalChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var source = RecoverySource(imagePath: root.appendingPathComponent("source.img").path)
        source.imageSize = 4096
        let config = RecoveryConfig(id: UUID().uuidString, createdAt: Date(), ownerUID: getuid(), source: source,
                                    jobPath: root.path, photos: true, videos: true, keepBroken: false, catalogOnly: true)
        let journal = RecoveryCatalog.journal(config)
        let sha = String(repeating: "0", count: 64)
        let first = RecoveryCandidate(name: "one.jpg", size: 512, time: 0, sample: sha, digest: "", runs: [.init(offset: 512, length: 512)])
        let next = RecoveryCandidate(name: "two.png", size: 512, time: 0, sample: sha, digest: "", runs: [.init(offset: 1024, length: 512)])
        let replacement = RecoveryCandidate(name: "two.png", size: 512, time: 100, sample: sha, digest: "", runs: next.runs)
        func line(_ item: RecoveryCandidate) throws -> Data { try JSONEncoder().encode(item) + Data([10]) }
        let line1 = try line(first), line2 = try line(next)
        try (line1 + line2.prefix(54)).write(to: journal)
        let initial = try RecoveryCatalog.readUpdate(config, after: nil)
        precondition(initial.reset && initial.records == [first])
        let output = try FileHandle(forWritingTo: journal)
        try output.seekToEnd()
        try output.write(contentsOf: line2.dropFirst(54))
        try output.write(contentsOf: line(replacement))
        try output.close()
        let appended = try RecoveryCatalog.readUpdate(config, after: initial.cursor)
        precondition(!appended.reset && appended.records == [replacement])
        let steady = try RecoveryCatalog.readUpdate(config, after: appended.cursor)
        precondition(!steady.reset && steady.records.isEmpty)
        let selected = try RecoveryCatalog.read(config, selected: [first.id])
        precondition(selected == [first])
        try line2.write(to: journal, options: .atomic)
        let replaced = try RecoveryCatalog.readUpdate(config, after: appended.cursor)
        precondition(replaced.reset && replaced.records == [next])
        print("PASS: live journal only consumes complete lines, updates duplicate IDs, and recognizes replacement")
    }
}
