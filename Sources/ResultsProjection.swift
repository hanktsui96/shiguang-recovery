// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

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
}

struct ResultsProjection {
    var items: [RecoveredMedia] = []
    var existing = 0
    var unmatched = 0
    var pending = 0
    var years: [Int] = []
}

// A scan-speed tick must never walk the media library. Classification and date
// ordering are rebuilt only when their input changes, on this background actor.
actor ResultsEngine {
    private struct Row {
        let item: RecoveredMedia
        let status: String
        let name: String
        let date: String?
        let year: Int?
    }
    private var revision = -1
    private var rows: [Row] = []
    private var orderedPhotos: [Row]?
    private var years: [Int] = []

    func project(index: MediaIndex, comparison: ComparisonSnapshot?, catalog: PhotoCatalog,
                 revision requested: Int, filter: ResultsFilter) -> ResultsProjection? {
        do {
            try Task.checkCancellation()
            if revision != requested {
                var next: [Row] = []; next.reserveCapacity(index.items.count)
                var foundYears = Set<Int>()
                for (i, item) in index.items.enumerated() {
                    if i % 256 == 0 { try Task.checkCancellation() }
                    let id = String(decoding: item.url.path.utf8, as: UTF8.self)
                    let record = comparison?.files[id]
                    let status = record?.valid(for: item) == true ? record!.status : "pending"
                    let cached = catalog.files[id]
                    let facts = cached?.valid(for: item) == true ? cached : nil
                    let year = facts?.year
                    if item.kind == .photo && !item.isThumbnail && status != "existing", let year { foundYears.insert(year) }
                    next.append(Row(item: item, status: status, name: item.name, date: facts?.date, year: year))
                }
                try Task.checkCancellation()
                rows = next; years = foundYears.sorted(); orderedPhotos = nil; revision = requested
            }
            if filter.media == .photo && filter.oldestFirst && orderedPhotos == nil {
                orderedPhotos = try rows.filter { $0.item.kind == .photo }.sorted { a, b in
                    try Task.checkCancellation()
                    if a.date != b.date { return (a.date ?? "9999") < (b.date ?? "9999") }
                    if a.item.modified != b.item.modified { return a.item.modified < b.item.modified }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            let source = filter.media == .photo && filter.oldestFirst ? orderedPhotos! : rows
            var result = ResultsProjection(years: years)
            for (i, row) in source.enumerated() {
                if i % 256 == 0 { try Task.checkCancellation() }
                let item = row.item
                guard (filter.media == .all || item.kind == filter.media),
                      (!filter.hideThumbnails || !item.isThumbnail) else { continue }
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
                if let year = filter.year {
                    guard item.kind == .photo && (year == 0 ? row.year == nil : row.year == year) else { continue }
                }
                if let from = filter.fromYear, let to = filter.toYear {
                    guard item.kind == .photo else { continue }
                    if let year = row.year { if year < from || year > to { continue } }
                    else if !filter.includeUnknown { continue }
                }
                guard (filter.photosAllowed || item.kind != .photo), (filter.videosAllowed || item.kind != .video),
                      filter.search.isEmpty || row.name.localizedCaseInsensitiveContains(filter.search) else { continue }
                result.items.append(item)
            }
            try Task.checkCancellation()
            return result
        } catch { return nil }
    }
}
