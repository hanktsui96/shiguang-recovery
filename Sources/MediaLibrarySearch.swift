// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation

struct MediaLibraryQuery {
    let kind: MediaChatIntent.Kind
    let scope: MediaChatScope
    let fromYear: Int?
    let toYear: Int?
    let disk: String
    let keyword: String

    private static let yearPattern = try! NSRegularExpression(pattern: #"(?<![0-9])(?:19|20)[0-9]{2}(?![0-9])"#)

    init?(_ intent: MediaChatIntent, conversation: [MediaChatTurn], limit: MediaChatScope = .all) {
        guard intent.action == .search, limit == .all || intent.scope == .all || limit == intent.scope else { return nil }
        let userText = conversation.filter { $0.role == "user" }.map(\.text)
        func quotedText(_ value: String) -> String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 100, userText.contains(where: { $0.localizedStandardContains(text) }) else { return "" }
            return text
        }
        // For an explicit single year, use what the user typed even when a model emits an open upper bound.
        let exactYear = userText.last.flatMap { text -> Int? in
            let matches = Self.yearPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            guard matches.count == 1, let range = Range(matches[0].range, in: text) else { return nil }
            let openBounds = [
                "before", "after", "since", "until", "through", "earlier", "later", "onward",
                "之前", "之后", "之後", "以前", "以后", "以後", "以来", "以來", "起", "往前", "往后",
                "以降", "より前", "より後", "まで"
            ]
            guard !openBounds.contains(where: { text.localizedStandardContains($0) }) else { return nil }
            return Int(text[range])
        }
        let earliest = exactYear ?? intent.fromYear, latest = exactYear ?? intent.toYear
        guard (0...9999).contains(earliest), (0...9999).contains(latest),
              earliest == 0 || latest == 0 || earliest <= latest else { return nil }
        kind = intent.kind
        scope = limit == .all ? intent.scope : limit
        fromYear = earliest == 0 ? nil : earliest
        toYear = latest == 0 ? nil : latest
        let diskTerm = quotedText(intent.disk)
        let generic = ["disk", "disks", "drive", "drives", "磁盤", "磁盘", "磁碟", "硬盤", "硬盘", "硬碟", "ディスク"]
        disk = generic.contains(diskTerm.lowercased()) ? "" : diskTerm
        keyword = quotedText(intent.keyword)
    }

    func includes(year: Int?) -> Bool {
        if fromYear == nil && toYear == nil { return true }
        guard let year else { return false }
        return (fromYear ?? 0)...(toYear ?? 9999) ~= year
    }

    var yearLabel: String? {
        switch (fromYear, toYear) {
        case (let first?, let last?): return first == last ? String(first) : "\(first)–\(last)"
        case (let first?, nil): return "\(first) →"
        case (nil, let last?): return "→ \(last)"
        case (nil, nil): return nil
        }
    }
}

struct MediaLibraryLocation: Hashable {
    enum Origin: String { case recovered, mounted }
    let id: String
    let name: String
    let origin: Origin
}

struct MediaLibraryHit: Identifiable {
    let media: RecoveredMedia
    let date: String?
    let job: RecoveryConfig?
    let volume: String?
    var id: String { media.id }
}

struct MediaLibraryGroup: Identifiable {
    let location: MediaLibraryLocation
    let files: [MediaLibraryHit]
    var id: MediaLibraryLocation { location }
}

struct MediaLibraryReport {
    let query: MediaLibraryQuery
    var groups: [MediaLibraryGroup] = []
    var checked = 0
    var unknownDates = 0
    var unreadable = 0
    var locationsChecked = 0
    var matches: Int { groups.reduce(0) { $0 + $1.files.count } }
}

enum MediaLibrarySearch {
    private struct Folder {
        let location: MediaLibraryLocation
        let url: URL
        var job: RecoveryConfig?
        var volume: DiskVolume?
    }

    private static func normalized(_ text: String) -> String {
        let chinese = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return chinese.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func folders(query: MediaLibraryQuery, jobs: [RecoveryConfig], disks: [RecoveryDisk]) -> [Folder] {
        let filter = normalized(query.disk)
        func matches(_ names: [String]) -> Bool {
            filter.isEmpty || names.contains(where: { normalized($0).contains(filter) })
        }
        var folders: [Folder] = []
        if query.scope != .mounted {
            var seen: Set<String> = []
            for job in jobs where job.ownerUID == getuid() && seen.insert(job.jobPath).inserted {
                let source = job.source
                guard matches([source.name, source.disk?.mediaName ?? "", source.disk?.device ?? ""]) else { continue }
                let id = source.disk.map { "\($0.id):\($0.size):\($0.mediaName)" } ?? source.imagePath ?? job.id
                let location = MediaLibraryLocation(id: id, name: source.name, origin: .recovered)
                folders.append(Folder(location: location, url: job.jobURL, job: job))
            }
        }
        if query.scope != .recovered {
            for disk in disks {
                let location = MediaLibraryLocation(id: disk.device, name: disk.name, origin: .mounted)
                for volume in disk.volumes {
                    guard let path = volume.mountPoint, matches([disk.name, disk.mediaName, disk.device, volume.name]) else { continue }
                    folders.append(Folder(location: location, url: URL(fileURLWithPath: path, isDirectory: true), volume: volume))
                }
            }
        }
        return folders
    }

    private static func mounted(_ volume: DiskVolume, at url: URL) -> Bool {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { return false }
        let device = withUnsafeBytes(of: fs.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let path = withUnsafeBytes(of: fs.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return device == "/dev/" + volume.device && path == url.path
    }

    static func search(_ query: MediaLibraryQuery, jobs: [RecoveryConfig], disks: [RecoveryDisk],
                       preferences: UserDefaults = .standard, progress: (String, Int) -> Void = { _, _ in }) async throws -> MediaLibraryReport {
        var report = MediaLibraryReport(query: query)
        var hits: [MediaLibraryLocation: [MediaLibraryHit]] = [:]
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let resultPaths = Set(jobs.map { $0.jobURL.resolvingSymlinksInPath().path })
        let labelData = query.keyword.isEmpty ? [:] : preferences.dictionaryRepresentation()
        var checkedLocations: Set<MediaLibraryLocation> = []

        for folder in folders(query: query, jobs: jobs, disks: disks) {
            try Task.checkCancellation()
            var root = stat()
            guard lstat(folder.url.path, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
                  folder.volume.map({ mounted($0, at: folder.url) }) ?? true else {
                report.unreadable += 1
                continue
            }
            progress(folder.location.name, report.checked)
            let isRecovery = folder.job != nil
            let photos = isRecovery ? PhotoCatalog.read(folder.url) : PhotoCatalog()
            let videos = isRecovery ? VideoCatalog.read(folder.url) : VideoCatalog()
            let comparison = isRecovery ? ComparisonFiles.read(folder.url) : nil
            let prefix = folder.url.resolvingSymlinksInPath().path + "/"
            var pendingErrors = 0
            let roots: [URL]
            if isRecovery {
                do {
                    roots = try fm.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: keys)
                        .filter { $0.lastPathComponent.hasPrefix("recup_dir.") }
                } catch {
                    report.unreadable += 1
                    continue
                }
            } else {
                roots = [folder.url]
            }
            checkedLocations.insert(folder.location)
            for directory in roots {
                var info = stat()
                guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_dev == root.st_dev,
                      let files = fm.enumerator(at: directory, includingPropertiesForKeys: keys,
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                               errorHandler: { _, _ in pendingErrors += 1; return !Task.isCancelled }) else {
                    report.unreadable += 1
                    continue
                }
                while let url = files.nextObject() as? URL {
                    try Task.checkCancellation()
                    if url.hasDirectoryPath {
                        if lstat(url.path, &info) != 0 || info.st_mode & S_IFMT != S_IFDIR || info.st_dev != root.st_dev ||
                            (!isRecovery && (url.lastPathComponent == "拾光恢復結果" || resultPaths.contains(url.path))) {
                            files.skipDescendants()
                        }
                        continue
                    }
                    let ext = url.pathExtension.lowercased()
                    guard MediaIndex.photoExtensions.contains(ext) || MediaIndex.videoExtensions.contains(ext),
                          var item = MediaIndex.recoveredFile(at: url), query.kind.includes(item.kind) else { continue }
                    if isRecovery {
                        guard !item.isThumbnail, comparison?.record(for: item)?.status != "existing" else { continue }
                    } else {
                        item.isThumbnail = false; item.isBroken = false
                    }
                    if !query.keyword.isEmpty && !item.name.localizedStandardContains(query.keyword) {
                        guard let job = folder.job, item.id.hasPrefix(prefix),
                              let data = labelData["mediaLabels." + job.id + "/" + item.id.dropFirst(prefix.count)] as? Data,
                              let record = try? JSONDecoder().decode(MediaLabels.self, from: data), record.applies(to: item),
                              record.tags.contains(where: { $0.localizedStandardContains(query.keyword) }) else { continue }
                    }
                    report.checked += 1
                    if report.checked.isMultiple(of: 128) { progress(folder.location.name, report.checked) }
                    let date: String?
                    if item.kind == .photo {
                        let saved = photos.version >= 2 || !PhotoDecoder.isSonyRAW(item.url) ? photos.facts(for: item) : nil
                        date = saved != nil ? saved?.date : autoreleasepool { PhotoCatalog.inspect(item).date }
                    } else if let saved = videos.facts(for: item) {
                        date = saved.date
                    } else {
                        date = await VideoCatalog.inspect(item).date
                    }
                    if date == nil { report.unknownDates += 1 }
                    guard query.includes(year: date.flatMap({ Int($0.prefix(4)) })) else { continue }
                    hits[folder.location, default: []].append(MediaLibraryHit(media: item, date: date, job: folder.job, volume: folder.volume?.device))
                }
            }
            report.unreadable += pendingErrors
        }
        try Task.checkCancellation()
        report.groups = hits.map { location, files in
            MediaLibraryGroup(location: location, files: files.sorted { a, b in
                if a.date != b.date { return (a.date ?? "") > (b.date ?? "") }
                return a.media.name.localizedStandardCompare(b.media.name) == .orderedAscending
            })
        }.sorted { a, b in
            if a.location.origin != b.location.origin { return a.location.origin == .recovered }
            return a.location.name.localizedStandardCompare(b.location.name) == .orderedAscending
        }
        report.locationsChecked = checkedLocations.count
        return report
    }
}
