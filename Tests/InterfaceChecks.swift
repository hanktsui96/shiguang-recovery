import Foundation
@main enum InterfaceChecks {
    @MainActor static func checkBrowser(_ defaults: UserDefaults) async throws {
        let model = AppModel(preferences: defaults, emptyWorkspace: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = RecoverySource(imagePath: "/demo/album.img", imageSize: 4096)
        let job = RecoveryConfig(id: UUID().uuidString, createdAt: Date(), ownerUID: getuid(), source: source, jobPath: folder.path, photos: true, videos: true, keepBroken: false)
        model.job = job; model.mediaFilter = .all
        let items = (0..<261).map { i in
            let kind: MediaKind = i == 120 ? .fragment : i == 121 ? .video : .photo
            return RecoveredMedia(url: folder.appendingPathComponent("recup_dir.1/f\(i).\(kind == .video ? "mp4" : "jpg")"),
                                  size: 100, modified: Date(timeIntervalSince1970: 1000), kind: kind, isThumbnail: false, isBroken: false)
        }
        model.index = MediaIndex(items: items, bytes: 26100)
        await model.waitForResults()
        precondition(model.limit == 120)
        model.loadNextPage(after: 120); model.loadNextPage(after: 120)
        precondition(model.limit == 240, "Duplicate appearances must not advance two pages")
        model.loadNextPage(after: 240); model.loadNextPage(after: 360)
        precondition(model.limit == 360)
        model.search = "f1"; await model.waitForResults()
        precondition(model.limit == 120)
        model.search = ""; await model.waitForResults()
        let first = model.openMedia(items[10])!, second = model.openMedia(items[15])!
        precondition(first !== second && model.previewDocuments.count == 2)
        model.movePreview(by: 1, in: first)
        precondition(first.cursor.current == items[11] && second.cursor.current == items[15])
        precondition(model.openMedia(items[15]) === second)
        let duplicate = model.openMedia(items[15], newWindow: true)!
        precondition(duplicate !== second && model.previewDocuments.count == 3)
        model.closePreview(first); model.closePreview(duplicate)
        precondition(second.isOpen && second.cursor.current == items[15])
        model.closePreview(second)
        let otherGallery = model.makeGallery()!
        otherGallery.mediaFilter = .video; await otherGallery.waitForResults()
        precondition(otherGallery.filteredItems == [items[121]] && model.mediaFilter == .all)
        model.index = MediaIndex(items: [], bytes: 0); await otherGallery.waitForResults()
        precondition(otherGallery.filteredItems.isEmpty)
        model.index = MediaIndex(items: items, bytes: 26100); await model.waitForResults()
        print("PASS: independent preview cursors, duplicate/focus/close and separate gallery filters tracking the existing index")
        model.openMedia(items[119]); model.movePreview(by: 1)
        precondition(model.previewItem == items[121] && model.browser?.offsets.count == 260)
        model.closePreview()
        precondition(model.galleryAnchor == items[121].id && model.limit == 240)
        model.openMedia(items[119])
        model.index.items.reverse(); await model.waitForResults()
        model.movePreview(by: 1)
        precondition(model.previewItem == items[121], "Live reordering must not skip or repeat items in an open browser")
        model.movePreview(by: -1); precondition(model.previewItem == items[119]); model.closePreview()
        model.openMedia(items[0]); model.movePreview(by: 1)
        precondition(model.previewItem == items[0] && model.browser?.hasNext == false); model.closePreview()
        model.openMedia(items.last!); model.movePreview(by: -1)
        precondition(model.previewItem == items.last && model.browser?.hasPrevious == false); model.closePreview()
        let mounted = [items[121], items[10], items[119]]
        let sourceWindow = model.openMedia(items[10], from: mounted)!
        model.movePreview(by: -1, in: sourceWindow)
        precondition(sourceWindow.cursor.current == items[121])
        model.movePreview(by: 1, in: sourceWindow); model.movePreview(by: 1, in: sourceWindow)
        precondition(sourceWindow.cursor.current == items[119] && !sourceWindow.cursor.hasNext)
        model.closePreview(sourceWindow)
        model.toggleFavorite(items[119])
        let other = AppModel(preferences: defaults, emptyWorkspace: true)
        other.job = job
        precondition(other.favorites == [items[119].id])
        model.toggleFavorite(items[0]); other.toggleFavorite(items[121])
        model.refreshFavorites()
        precondition(model.favorites == [items[0].id, items[119].id, items[121].id], "Independent windows must retain both additions")
        model.favoritesOnly = true; model.mediaFilter = .video; await model.waitForResults()
        precondition(model.filteredItems == [items[121]])
        model.mediaFilter = .all; await model.waitForResults()
        precondition(model.filteredItems == [items[121],items[119],items[0]])
        model.openMedia(items[121]); model.toggleFavorite(items[121])
        precondition(model.previewItem == items[119])
        model.movePreview(by: 1); model.toggleFavorite(items[0])
        precondition(model.previewItem == items[119])
        model.toggleFavorite(items[119]); await model.waitForResults()
        precondition(model.browser == nil && model.filteredItems.isEmpty)
        other.refreshFavorites(); precondition(other.favorites.isEmpty)
        model.toggleFavorite(items[0])
        var different = job; different.id = UUID().uuidString; model.job = different
        precondition(model.favorites.isEmpty && !model.favoritesOnly)
        model.job = job; precondition(model.favorites == [items[0].id])
        let real = folder.appendingPathComponent("real")
        let dir = real.appendingPathComponent("recup_dir.1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("sample.jpg"))
        // On macOS the temp directory is opened under /var but the enumerator
        // returns /private/var paths. Use a real indexed file to cover that case.
        var diskJob = job; diskJob.id = UUID().uuidString; diskJob.jobPath = real.path
        model.job = diskJob
        let indexed = MediaIndex.read(diskJob.jobURL).items
        precondition(indexed.count == 1)
        model.toggleFavorite(indexed[0]); other.job = diskJob
        precondition(other.favorites.contains(indexed[0].id), "A different spelling of the backing path must not lose stars")
        try JobFiles.write(diskJob, to: diskJob.configURL)
        let reopened = AppModel(preferences: defaults, emptyWorkspace: true)
        try reopened.openExistingJob(at: diskJob.jobURL)
        precondition(reopened.section == .results && reopened.job?.id == diskJob.id && reopened.previewItem == nil)
        reopened.index = MediaIndex(items: indexed, bytes: indexed[0].size)
        await reopened.waitForResults()
        reopened.openMedia(indexed[0])
        precondition(reopened.previewItem == indexed[0])
        reopened.closePreview()
        precondition(reopened.previewItem == nil && reopened.section == .results && reopened.favorites.contains(indexed[0].id))
        var fragment = indexed[0]
        fragment.kind = .fragment; fragment.url = dir.appendingPathComponent("f120_mdat.MOV")
        precondition(fragment.isVideoFile)
        reopened.openMedia(fragment)
        precondition(reopened.previewItem == fragment, "MOV fragments open inside the browser")
        reopened.closePreview()
        precondition(reopened.saveVisionLabels(["街道", "腳踏車"], model: "fixture", item: indexed[0], jobID: diskJob.id))
        reopened.search = "腳踏車"; await reopened.waitForResults()
        precondition(reopened.filteredItems == indexed)
        other.refreshVisionLabels()
        precondition(other.tags(for: indexed[0]) == ["街道", "腳踏車"])
        var changed = indexed[0]; changed.size += 1
        reopened.index = MediaIndex(items: [changed], bytes: changed.size)
        await reopened.waitForResults()
        precondition(reopened.filteredItems.isEmpty && reopened.tags(for: changed).isEmpty)
        precondition(!reopened.saveVisionLabels(["過期"], model: "fixture", item: changed, jobID: diskJob.id))
        print("PASS: MOV fragments stay in the app; visual tags persist by job, match gallery searches and expire when the file changes")
        print("PASS: opening a recovery folder selects Files; opening a media item presents the browser and closing returns to the same job")
        print("PASS: automatic pagination boundaries, filtered photo/video navigation during live refresh, skip fragments, return to grid position, favorite persistence and cross-window changes")
    }
    @MainActor static func main() async throws {
        let table = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let guideURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("manual.json")
        let guide = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: guideURL))
        precondition(Set(guide.keys) == Set(["scan", "comparison", "dates", "browser", "duplicates", "playback", "windows", "vision"]))
        for language in InterfaceLanguage.allCases {
            let source = language == .simplified ? "zh-Hant" : language == .cantoneseSimplified ? "yue-Hant" : language.rawValue
            for (topic, translations) in guide {
                precondition(translations[source]?.isEmpty == false, "Missing manual topic \(topic) for \(source)")
            }
            precondition(I18n.text("vision", language: language, table: guide).contains("11434"))
            precondition(I18n.text("dates", language: language, table: guide).contains("2020"))
            for key in ["feature_manual", "manual_find", "manual_no_results", "title", "start_menu"] {
                precondition(table[key]?[source]?.isEmpty == false)
            }
        }
        let keys = ["start", "pause", "resume", "compare", "existing", "unmatched", "pending", "read_only", "scan", "files", "history", "scan_speed", "tip_scan_speed", "close", "preview_unavailable", "preview_excerpt", "preview_changed", "preview_needs_ffmpeg", "disk_access_help", "favorite_add", "favorite_remove", "favorites_only", "previous_media", "next_media", "file_info", "capture_date", "modified_date", "copy_file", "drag_to_copy", "local_vision", "analyze_media", "vision_offline", "vision_no_model", "vision_failed", "play_pause", "play_position", "play_speed", "sound_volume", "mute_sound", "settings", "autoplay_on_open", "preview_window_size", "window_size_standard", "window_size_large", "recenter_preview", "open_new_window", "new_gallery_window", "tile_previews", "cancel"]
        for language in InterfaceLanguage.allCases {
            for key in keys {
                let value = I18n.text(key, language: language, table: table)
                precondition(!value.isEmpty && value != key, "Missing \(language.rawValue):\(key)")
            }
        }
        precondition(InterfaceLanguage.allCases.count == 30)
        precondition(Array(InterfaceLanguage.allCases.prefix(4)).map(\.name) == ["繁體中文", "繁體粵語中文", "简体中文", "简体粤语中文"])
        let suite = "workspace-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(preferences: defaults)
        let workspace = RecoveryWorkspace(model: model)
        precondition(workspace.current === model && model.section == .scan && !model.disks.isEmpty)
        // An upgrade must open the same workspace regardless of the old tutorial preference.
        for completed in [false, true] {
            defaults.set(completed, forKey: "didFinishSummerOpening")
            precondition(AppModel(preferences: defaults).section == .scan)
        }
        let first = model.disks[0]
        var second = first
        second.device = "demo-b"; second.partitionUUIDs = ["SECOND"]
        workspace.updateDisks([first, second])
        model.chooseDisk(first)
        precondition(workspace.current.section == .scan)
        model.state = RecoveryState(phase: .scanning, message: "fixture", offset: 2048)
        model.search = "old"
        model.chooseDisk(second)
        let other = workspace.current
        precondition(other !== model && other.selectedDiskID == second.id && !other.busy)
        other.state = RecoveryState(phase: .paused, message: "fixture", offset: 512)
        other.chooseDisk(first)
        precondition(workspace.current === model && model.busy && model.state?.offset == 2048 && model.search == "old")
        model.section = .history
        precondition(workspace.current === model && model.search == "old" && model.busy)
        model.section = .results
        precondition(model.state?.offset == 2048 && other.state?.phase == .paused)
        model.state = nil; model.search = ""
        precondition(model.demoMode, "Run with --demo to isolate from real recovery jobs")
        let date = Date(timeIntervalSince1970: 1_000_000)
        let items = (0..<5).map { RecoveredMedia(url: URL(fileURLWithPath: "/tmp/DEMO/f\($0).jpg"), size: 1000, modified: date, kind: .photo, isThumbnail: $0 == 4, isBroken: false) }
        model.index = MediaIndex(items: items, bytes: 5000)
        model.openMedia(items[0])
        precondition(model.previewItem?.id == items[0].id, "Photos must open inside the app")
        model.closePreview()
        var records: [String: FileComparison] = [:]
        for (i, status) in ["existing", "unmatched", "error"].enumerated() { records[items[i].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: status, original: "/tmp/DEMO/original.jpg", reason: "fixture") }
        records[items[4].id] = FileComparison(size: 1000, modified: date.timeIntervalSince1970, status: "existing", original: "", reason: "fixture")
        model.comparison = ComparisonSnapshot(phase: "complete", message: "", pid: 0, updated: 0, sourceCount: 1, sourceErrors: 0, readErrors: 1, catalogComplete: true, bytesRead: 1000, total: 5, checked: 4, existing: 2, unmatched: 1, pending: 1, files: records)
        await model.waitForResults()
        precondition(model.filteredItems.map(\.id) == [items[1],items[2],items[3]].map(\.id), "Only confirmed exact matches may be hidden")
        await model.waitForResults()
        precondition(model.comparisonCounts.existing == 1 && model.comparisonCounts.pending == 2)
        model.openMedia(items[3])
        model.section = .history
        precondition(model.previewItem?.id == items[3].id)
        model.closePreview()
        model.section = .results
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
        try await checkBrowser(defaults)
        print("PASS: language packs; stale matches/dates; video year, unknown date and range preserve category; mixed-media years; retained errors/pending; latest search")
    }
}
