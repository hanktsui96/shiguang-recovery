// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation

struct VideoFacts: Codable {
    var size: Int64
    var modified: Double
    var date: String?
    var dateSource: String?
    var year: Int? { date.flatMap { Int($0.prefix(4)) } }
    func valid(for item: RecoveredMedia) -> Bool { size == item.size && abs(modified - item.modified.timeIntervalSince1970) < 0.002 }
}

struct VideoCatalog: Codable {
    var version = 2
    var files: [String: VideoFacts] = [:]
    func facts(for item: RecoveredMedia) -> VideoFacts? {
        guard let value = files[item.id], value.valid(for: item) else { return nil }
        return value
    }
    static func read(_ job: URL) -> VideoCatalog {
        guard let data = try? Data(contentsOf: job.appendingPathComponent("影片日期索引.json")),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.version == 2 else { return Self() }
        return value
    }
    static func normalizedDate(_ raw: String) -> String? {
        guard let value = PhotoCatalog.normalizedDate(raw), !["1904-01-01", "1970-01-01"].contains(value) else { return nil }
        return value
    }
    static func inspect(_ item: RecoveredMedia) async -> VideoFacts {
        var facts = VideoFacts(size: item.size, modified: item.modified.timeIntervalSince1970)
        guard !Task.isCancelled, PhotoDecoder.isCurrentFile(item) else { return facts }
        let asset = AVURLAsset(url: item.url)
        let recorded: (String, String)? = await withTaskCancellationHandler {
            // Read original date strings before AVAsset.creationDate normalizes
            // them to UTC, which can move a New Year's Eve recording to January.
            let identifiers: [AVMetadataIdentifier] = [.quickTimeMetadataCreationDate, .isoUserDataDate, .quickTimeUserDataCreationDate, .commonIdentifierCreationDate]
            for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
                let items = (try? await asset.loadMetadata(for: format)) ?? []
                for identifier in identifiers {
                    for metadata in items where metadata.identifier == identifier {
                        if let text = try? await metadata.load(.stringValue), let date = normalizedDate(text) { return (date, identifier.rawValue) }
                    }
                }
            }
            guard !Task.isCancelled, let metadata = try? await asset.load(.creationDate) else { return nil }
            if let text = try? await metadata.load(.stringValue), let date = normalizedDate(text) { return (date, "AVAsset.creationDate") }
            if let value = try? await metadata.load(.dateValue), let date = normalizedDate(ISO8601DateFormatter().string(from: value)) { return (date, "AVAsset.creationDate") }
            return nil
        } onCancel: { asset.cancelLoading() }
        if let recorded, !Task.isCancelled, PhotoDecoder.isCurrentFile(item) { facts.date = recorded.0; facts.dateSource = recorded.1 }
        // Only metadata stored inside the video. Never use the recovery file's
        // creation/modification time as a recording date.
        return facts
    }
    static func build(_ items: [RecoveredMedia], job: URL?, cached: VideoCatalog) async -> VideoCatalog {
        var result = cached
        let pending = items.filter { $0.kind == .video && !$0.isThumbnail && cached.facts(for: $0) == nil }
        await withTaskGroup(of: (String, VideoFacts).self) { group in
            var iterator = pending.makeIterator()
            for _ in 0..<3 {
                if let item = iterator.next() { group.addTask { (item.id, await inspect(item)) } }
            }
            while let (id, value) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                result.files[id] = value
                if let item = iterator.next() { group.addTask { (item.id, await inspect(item)) } }
            }
        }
        if !Task.isCancelled, let job, let data = try? JSONEncoder().encode(result) {
            try? data.write(to: job.appendingPathComponent("影片日期索引.json"), options: .atomic)
        }
        return result
    }
}
