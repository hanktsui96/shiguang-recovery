// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

@main enum ResultsPerformanceChecks {
    @MainActor static func main() async throws {
        let model = AppModel()
        precondition(model.demoMode)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--local-job"), args.indices.contains(i + 1) {
            let job = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            model.index = await Task.detached { MediaIndex.read(job) }.value
            model.comparison = await Task.detached { ComparisonFiles.read(job) }.value
            model.photoCatalog = await Task.detached { PhotoCatalog.read(job) }.value
        } else {
            let date = Date(timeIntervalSince1970: 1_000_000)
            let items = (0..<50_000).map {
                RecoveredMedia(url: URL(fileURLWithPath: "/tmp/DEMO/拾光相簿/recup_dir.1/f\($0).jpg"), size: 1000,
                    modified: date, kind: .photo, isThumbnail: $0 % 10 == 0, isBroken: false)
            }
            model.index = MediaIndex(items: items, bytes: 50_000_000)
            var records: [String: FileComparison] = [:]
            for (i, item) in items.enumerated() {
                records[item.id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970,
                    status: i % 3 == 0 ? "existing" : "unmatched", original: "", reason: "fixture")
            }
            model.comparison = ComparisonSnapshot(phase: "complete", message: "", pid: 0, updated: 1,
                sourceCount: 1, sourceErrors: 0, readErrors: 0, catalogComplete: true, bytesRead: 0,
                total: items.count, checked: items.count, existing: 0, unmatched: 0, pending: 0, files: records)
        }
        let heartbeat = Task { @MainActor () -> Double in
            var last = ProcessInfo.processInfo.systemUptime, longest = 0.0
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 10_000_000)
                let now = ProcessInfo.processInfo.systemUptime
                longest = max(longest, now - last); last = now
            }
            return longest
        }
        await model.waitForResults()
        let count = model.filteredItems.count
        var checksum = 0
        let started = ProcessInfo.processInfo.systemUptime
        for _ in 0..<1000 {
            for _ in 0..<5 { let c = model.comparisonCounts; checksum += c.existing + c.unmatched + c.pending }
            for _ in 0..<4 { checksum += model.filteredItems.count }
            checksum += model.mediaYears.count
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        precondition(checksum > 0 && count > 0)
        precondition(elapsed < 0.1, "UI redraw access must not scale with library size")
        model.search = "f111"; model.search = "f222"; model.search = "f333"
        await model.waitForResults()
        precondition(model.filteredItems.allSatisfy { $0.name.localizedCaseInsensitiveContains("f333") })
        let delay = await heartbeat.value
        precondition(delay < 0.25, "Background classification must leave the main actor responsive")
        print("PASS: \(model.index.items.count) files; 1,000 cached UI data reads \(String(format: "%.4f", elapsed)) s; main-actor heartbeat max \(String(format: "%.4f", delay)) s; latest-search cancellation")
    }
}
