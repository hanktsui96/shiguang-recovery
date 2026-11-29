// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

struct MediaLabels: Codable, Equatable {
    let tags: [String]
    let model: String
    let size: Int64
    let modified: TimeInterval
    func applies(to item: RecoveredMedia) -> Bool {
        size == item.size && abs(modified - item.modified.timeIntervalSince1970) < 0.002
    }
}

struct ResultsFilter: Equatable {
    var media: MediaKind
    var existing: ExistingFilter
    var hideThumbnails: Bool
    var search: String
    var year: Int?
    var fromYear: Int?
    var toYear: Int?
    var includeUnknown: Bool
    var oldestFirst: Bool
    var photosAllowed: Bool
    var videosAllowed: Bool
    var favorites: Set<String>? = nil
}

struct ResultsProjection {
    var items: [RecoveredMedia] = []
    var existing = 0
    var unmatched = 0
    var pending = 0
    var years: [Int] = []
    var previewOffsets: [Int] = []
    var previewPositions: [String: Int] = [:]
}

// A browser keeps the displayed order from the moment a file was opened. A live
// scan or a date-index update can refresh the grid without moving the current file.
struct MediaBrowserCursor {
    let items: [RecoveredMedia]
    var offsets: [Int]
    var position: Int
    let favoritesOnly: Bool
    let openedID: String
    var current: RecoveredMedia { items[offsets[position]] }
    var hasPrevious: Bool { position > 0 }
    var hasNext: Bool { position + 1 < offsets.count }
}

// A scan-speed tick must never walk the media library. Classification and date
// ordering are rebuilt only when their input changes, on this background actor.
actor ResultsEngine {
    private struct Row {
        let item: RecoveredMedia
        let id: String
        let status: String
        let name: String
        let tags: [String]
        let date: String?
        let year: Int?
    }
    private var revision = -1
    private var rows: [Row] = []
    private var orderedMedia: [MediaKind: [Row]] = [:]

    func project(index: MediaIndex, comparison: ComparisonSnapshot?, catalog: PhotoCatalog, videos: VideoCatalog, labels: [String: MediaLabels] = [:],
                 revision requested: Int, filter: ResultsFilter) -> ResultsProjection? {
        do {
            try Task.checkCancellation()
            if revision != requested {
                var next: [Row] = []; next.reserveCapacity(index.items.count)
                for (i, item) in index.items.enumerated() {
                    if i % 256 == 0 { try Task.checkCancellation() }
                    let id = String(decoding: item.url.path.utf8, as: UTF8.self)
                    let record = comparison?.files[id]
                    let status = record?.valid(for: item) == true ? record!.status : "pending"
                    let cached = catalog.files[id]
                    let facts = cached?.valid(for: item) == true ? cached : nil
                    let video = videos.files[id]
                    let videoFacts = video?.valid(for: item) == true ? video : nil
                    let date = item.kind == .video ? videoFacts?.date : facts?.date
                    let year = item.kind == .video ? videoFacts?.year : facts?.year
                    let label = labels[id]
                    next.append(Row(item: item, id: id, status: status, name: item.name,
                                    tags: label?.applies(to: item) == true ? label!.tags : [], date: date, year: year))
                }
                try Task.checkCancellation()
                rows = next; orderedMedia.removeAll(); revision = requested
            }
            let ordered = [.photo, .video].contains(filter.media) && filter.oldestFirst
            if ordered && orderedMedia[filter.media] == nil {
                orderedMedia[filter.media] = try rows.filter { $0.item.kind == filter.media }.sorted { a, b in
                    try Task.checkCancellation()
                    if a.date != b.date { return (a.date ?? "9999") < (b.date ?? "9999") }
                    if a.item.modified != b.item.modified { return a.item.modified < b.item.modified }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            let source = ordered ? orderedMedia[filter.media]! : rows
            var result = ResultsProjection()
            var years = Set<Int>()
            for (i, row) in source.enumerated() {
                if i % 256 == 0 { try Task.checkCancellation() }
                let item = row.item
                guard (filter.media == .all || item.kind == filter.media),
                      (!filter.hideThumbnails || !item.isThumbnail) else { continue }
                if let favorites = filter.favorites, !favorites.contains(row.id) { continue }
                switch row.status {
                case "existing": result.existing += 1
                case "unmatched": result.unmatched += 1
                default: result.pending += 1
                }
                switch filter.existing {
                case .all: break
                case .exclude: if row.status == "existing" { continue }
                case .existing: if row.status != "existing" { continue }
                case .unmatched: if row.status != "unmatched" { continue }
                case .pending: if row.status != "pending" && row.status != "error" { continue }
                }
                guard (filter.photosAllowed || item.kind != .photo), (filter.videosAllowed || item.kind != .video),
                      filter.search.isEmpty || row.name.localizedCaseInsensitiveContains(filter.search)
                        || row.tags.contains(where: { $0.localizedCaseInsensitiveContains(filter.search) }) else { continue }
                if let year = row.year { years.insert(year) }
                if let year = filter.year {
                    guard year == 0 ? row.year == nil : row.year == year else { continue }
                }
                if let from = filter.fromYear, let to = filter.toYear {
                    if let year = row.year { if year < from || year > to { continue } }
                    else if !filter.includeUnknown { continue }
                }
                if item.kind == .photo || item.kind == .video || filter.media == .fragment {
                    result.previewPositions[row.id] = result.previewOffsets.count
                    result.previewOffsets.append(result.items.count)
                }
                result.items.append(item)
            }
            try Task.checkCancellation()
            result.years = years.sorted()
            return result
        } catch { return nil }
    }
}
