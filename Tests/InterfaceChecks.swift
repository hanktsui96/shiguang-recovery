import Foundation
@main enum InterfaceChecks {
    @MainActor static func main() throws {
        let table = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let keys = ["start", "pause", "resume", "compare", "existing", "unmatched", "pending", "read_only", "scan", "files", "history"]
        for language in InterfaceLanguage.allCases {
            for key in keys {
                let value = I18n.text(key, language: language, table: table)
                precondition(!value.isEmpty && value != key, "Missing \(language.rawValue):\(key)")
            }
        }
        precondition(InterfaceLanguage.allCases.count == 30)
        precondition(Array(InterfaceLanguage.allCases.prefix(4)).map(\.name) == ["繁體中文", "繁體粵語中文", "简体中文", "简体粤语中文"])
        let model = AppModel()
        precondition(model.demoMode, "Run with --demo to isolate from real recovery jobs")
        let date = Date(timeIntervalSince1970: 1_000_000)
        let items = (0..<5).map { RecoveredMedia(url: URL(fileURLWithPath: "/tmp/DEMO/f\($0).jpg"), size: 1000, modified: date, kind: .photo, isThumbnail: $0 == 4, isBroken: false) }
        model.index = MediaIndex(items: items, bytes: 5000)
        var records: [String: FileComparison] = [:]
        for (i, status) in ["existing", "unmatched", "error"].enumerated() { records[items[i].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: status, original: "/tmp/DEMO/original.jpg", reason: "fixture") }
        records[items[4].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: "existing", original: "", reason: "fixture")
        model.comparison = ComparisonSnapshot(phase: "complete", message: "", pid: 0, updated: 0, sourceCount: 1, sourceErrors: 0, readErrors: 1, catalogComplete: true, bytesRead: 1000, total: 5, checked: 4, existing: 2, unmatched: 1, pending: 1, files: records)
        precondition(model.filteredItems.map(\.id) == [items[1],items[2],items[3]].map(\.id), "Only confirmed exact matches may be hidden")
        precondition(model.comparisonCounts.existing == 1 && model.comparisonCounts.pending == 2)
        model.existingFilter = .pending
        precondition(model.filteredItems.count == 2, "Errors and unknown files remain visible")
        model.existingFilter = .existing
        precondition(model.filteredItems.count == 1)
        model.index.items[0].size += 1
        precondition(model.filteredItems.isEmpty, "A changed recovered file must be re-compared")
        model.chooseMartian(.cantoneseTraditional)
        precondition(model.language == .cantoneseTraditional && model.martianMode)
        model.chooseLanguage(.japanese)
        precondition(model.language == .japanese && !model.martianMode)
        print("PASS: 30 core language packs, exact Chinese labels, stale-match invalidation, default existing exclusion, errors/pending retained, thumbnail counts, Mars/base-language switching")
    }
}
