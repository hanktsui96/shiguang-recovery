import Foundation
@main enum InterfaceChecks {
    @MainActor static func main() async throws {
        let table = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let keys = ["start", "pause", "resume", "compare", "existing", "unmatched", "pending", "read_only", "scan", "files", "history", "scan_speed", "tip_scan_speed", "close", "preview_unavailable", "preview_excerpt", "preview_changed", "preview_needs_ffmpeg", "disk_access_help"]
        for language in InterfaceLanguage.allCases {
            for key in keys {
                let value = I18n.text(key, language: language, table: table)
                precondition(!value.isEmpty && value != key, "Missing \(language.rawValue):\(key)")
            }
        }
        precondition(InterfaceLanguage.allCases.count == 30)
        precondition(Array(InterfaceLanguage.allCases.prefix(4)).map(\.name) == ["繁體中文", "繁體粵語中文", "简体中文", "简体粤语中文"])
        let suite = "opening-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(openingDefaults: defaults)
        precondition(model.showingOpening && !model.workspaceLoaded && model.disks.isEmpty && model.job == nil)
        model.leaveOpening()
        precondition(!model.showingOpening && model.workspaceLoaded)
        precondition(!AppModel(openingDefaults: defaults).showingOpening)
        let workspace = RecoveryWorkspace(model: model)
        let first = model.disks[0]
        var second = first
        second.device = "demo-b"; second.partitionUUIDs = ["SECOND"]
        workspace.updateDisks([first, second])
        model.chooseDisk(first)
        model.state = RecoveryState(phase: .scanning, message: "fixture", offset: 2048)
        model.search = "old"
        model.chooseDisk(second)
        let other = workspace.current
        precondition(other !== model && other.selectedDiskID == second.id && !other.busy)
        other.state = RecoveryState(phase: .paused, message: "fixture", offset: 512)
        other.chooseDisk(first)
        precondition(workspace.current === model && model.busy && model.state?.offset == 2048 && model.search == "old")
        model.replayOpening(); model.leaveOpening()
        precondition(model.state?.offset == 2048 && other.state?.phase == .paused)
        model.state = nil; model.search = ""
        precondition(model.demoMode, "Run with --demo to isolate from real recovery jobs")
        let date = Date(timeIntervalSince1970: 1_000_000)
        let items = (0..<5).map { RecoveredMedia(url: URL(fileURLWithPath: "/tmp/DEMO/f\($0).jpg"), size: 1000, modified: date, kind: .photo, isThumbnail: $0 == 4, isBroken: false) }
        model.index = MediaIndex(items: items, bytes: 5000)
        model.openMedia(items[0])
        precondition(model.previewItem?.id == items[0].id, "Photos must open inside the app")
        model.previewItem = nil
        var records: [String: FileComparison] = [:]
        for (i, status) in ["existing", "unmatched", "error"].enumerated() { records[items[i].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: status, original: "/tmp/DEMO/original.jpg", reason: "fixture") }
        records[items[4].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: "existing", original: "", reason: "fixture")
        model.comparison = ComparisonSnapshot(phase: "complete", message: "", pid: 0, updated: 0, sourceCount: 1, sourceErrors: 0, readErrors: 1, catalogComplete: true, bytesRead: 1000, total: 5, checked: 4, existing: 2, unmatched: 1, pending: 1, files: records)
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [items[1],items[2],items[3]].map(\.id), "Only confirmed exact matches may be hidden")
        await model.waitForResults()
        precondition(model.comparisonCounts.existing == 1 && model.comparisonCounts.pending == 2)
        model.existingFilter = .pending
        await model.waitForResults()
        precondition(model.filteredItems.count == 2, "Errors and unknown files remain visible")
        model.existingFilter = .existing
        await model.waitForResults()
        precondition(model.filteredItems.count == 1)
        model.index.items[0].size += 1
        await model.waitForResults()
        precondition(model.filteredItems.isEmpty, "A changed recovered file must be re-compared")
        model.existingFilter = .exclude
        model.photoCatalog.files[items[1].id] = PhotoFacts(size: 1000, modified: date.timeIntervalSince1970, width: 640, height: 480, date: "2015-03-10", dateSource: "Exif.DateTimeOriginal")
        model.photoCatalog.files[items[3].id] = PhotoFacts(size: 1000, modified: date.timeIntervalSince1970, width: 640, height: 480, date: "2011-03-10", dateSource: "Exif.DateTimeOriginal")
        await model.waitForResults()
        precondition(model.mediaYears == [2011, 2015])
        await model.waitForResults()
        precondition(model.filteredItems.first?.id == items[3].id, "Camera date order must precede recovery timestamp order")
        model.selectedYear = 2015
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [items[1].id])
        model.selectedYear = 0
        await model.waitForResults()
        precondition(Set(model.filteredItems.map(\.id)) == Set([items[0].id, items[2].id]))
        model.selectedYear = nil
        model.applyYearRange(2012, 2020)
        await model.waitForResults()
        precondition(Set(model.filteredItems.map(\.id)) == Set([items[0].id, items[1].id, items[2].id]), "Unknown dates must be retained by default")
        model.includeUnknownDates = false
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [items[1].id])
        model.clearYearFilter()
        model.search = "f1"
        model.search = "f3"
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [items[3].id], "A cancelled older search must not replace the latest results")
        model.search = ""
        await model.waitForResults()
        let movies = (0..<3).map { RecoveredMedia(url: URL(fileURLWithPath: "/tmp/DEMO/movie\($0).mp4"), size: 1000, modified: date, kind: .video, isThumbnail: false, isBroken: false) }
        model.index = MediaIndex(items: items + movies, bytes: 8000)
        model.videoCatalog.files[movies[0].id] = VideoFacts(size: 1000, modified: date.timeIntervalSince1970, date: "2015-03-11", dateSource: "AVAsset.creationDate")
        model.videoCatalog.files[movies[1].id] = VideoFacts(size: 1000, modified: date.timeIntervalSince1970, date: "2018-09-01", dateSource: "AVAsset.creationDate")
        model.mediaFilter = .video
        await model.waitForResults()
        precondition(model.mediaYears == [2015, 2018], "The video menu must use video dates, not photo-only years")
        model.selectYear(2015)
        await model.waitForResults()
        precondition(model.mediaFilter == .video && model.filteredItems.map(\.id) == [movies[0].id], "Selecting a video year must preserve the video category")
        model.selectYear(0)
        await model.waitForResults()
        precondition(model.mediaFilter == .video && model.filteredItems.map(\.id) == [movies[2].id])
        model.includeUnknownDates = true
        model.applyYearRange(2012, 2020)
        await model.waitForResults()
        precondition(model.mediaFilter == .video && Set(model.filteredItems.map(\.id)) == Set(movies.map(\.id)), "Video ranges must retain unknown dates when enabled")
        model.includeUnknownDates = false
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [movies[0].id, movies[1].id])
        model.selectYear(2015); model.mediaFilter = .all
        await model.waitForResults()
        precondition(model.mediaFilter == .all && Set(model.filteredItems.map(\.id)) == Set([items[1].id, movies[0].id]), "All-media years must include matching photos and videos")
        model.clearYearFilter(); model.mediaFilter = .video
        model.index.items[5].size += 1
        await model.waitForResults()
        precondition(model.mediaYears == [2018], "Changed video files must not retain stale dates")
        model.chooseMartian(.cantoneseTraditional)
        precondition(model.language == .cantoneseTraditional && model.martianMode)
        model.chooseLanguage(.japanese)
        precondition(model.language == .japanese && !model.martianMode)
        print("PASS: language packs; stale matches/dates; video year, unknown date and range preserve category; mixed-media years; retained errors/pending; latest search")
    }
}
