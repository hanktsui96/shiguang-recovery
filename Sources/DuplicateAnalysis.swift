// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

enum DuplicateKind: String, CaseIterable {
    case exact = "dupe_exact"
    case versions = "dupe_versions"
    case review = "dupe_review"
}

struct DuplicateGroup: Identifiable {
    let id: String
    var kind: DuplicateKind, files: [DuplicateFile], evidence: Set<String>
    var memberEvidence: [String: Set<String>] = [:]
    var recommended: DuplicateFile? { files.first(where: \.verified) }
    static func preferred(_ a: DuplicateFile, _ b: DuplicateFile) -> Bool {
        if a.verified != b.verified { return a.verified }
        if a.pixels != b.pixels { return a.pixels > b.pixels }
        if a.media.isThumbnail != b.media.isThumbnail { return !a.media.isThumbnail }
        if a.media.size != b.media.size { return a.media.size > b.media.size }
        return a.relative < b.relative
    }
}

struct DuplicateReport {
    var groups = [DuplicateGroup](), total = 0, skipped = 0, visualUnavailable = 0
}
private struct DuplicateContent {
    var copies: [DuplicateFile], sample: DuplicateEvidence
    var rep: DuplicateFile { copies[0] }
}

enum DuplicateAnalysis {
    private typealias Match = (DuplicateKind, Set<String>)
    private static func lightDistance(_ a: DuplicateFrame, _ b: DuplicateFrame) -> Int {
        min((a.hash ^ b.hash).nonzeroBitCount, (a.cropHash ^ b.hash).nonzeroBitCount, (a.hash ^ b.cropHash).nonzeroBitCount)
    }
    private static func matchPhoto(_ a: DuplicateEvidence, _ b: DuplicateEvidence) -> Match? {
        guard let x = a.frames.first, let y = b.frames.first, lightDistance(x, y) <= 24 else { return nil }
        let difference = x.distance(y)
        let sameShape = abs(a.aspect / b.aspect - 1) < 0.014
        if difference.mean <= 3.6 && difference.worstTile <= 12 && sameShape && x.detailed && y.detailed && !a.multiImage
            && !b.multiImage && (a.capture.isEmpty || b.capture.isEmpty || a.capture == b.capture)
        {
            if (a.width != b.width || a.height != b.height) || difference.mean < 1 && difference.worstTile < 3 {
                return (.versions, ["dupe_aligned"])
            }
        }
        if difference.mean < 19 && (difference.mean < 4 || x.detailed && y.detailed) {
            return (.review, ["dupe_photo_diff"])
        }
        guard x.detailed && y.detailed else { return nil }
        for inset in [2, 3, 4] {
            if x.distance(y, crop: inset).mean < 13 || y.distance(x, crop: inset).mean < 13 {
                return (.review, ["dupe_crop"])
            }
        }
        for (dx, dy) in [(-2, 0), (2, 0), (0, -2), (0, 2)] where x.distance(y, dx: dx, dy: dy).mean < 13 {
            return (.review, ["dupe_crop"])
        }
        return nil
    }
    private static func matchVideo(_ a: DuplicateEvidence, _ b: DuplicateEvidence) -> Match? {
        guard a.frames.count == DuplicateProbe.fractions.count, b.frames.count == a.frames.count else { return nil }
        var aligned = 0
        var strict = true
        for (x, y) in zip(a.frames, b.frames) {
            let delta = x.distance(y)
            if delta.mean <= 20 { aligned += 1 }
            if delta.mean > 6 || delta.worstTile > 16 { strict = false }
        }
        if aligned < 3 {
            let shared = a.frames.filter { x in
                x.detailed && b.frames.contains { y in y.detailed && lightDistance(x, y) < 14 && x.distance(y).mean < 12 }
            }
            guard shared.count >= 2 else { return nil }
            strict = false
        }
        var reasons: Set<String> = ["dupe_frames"]
        if abs(a.duration - b.duration) > min(0.4, max(0.09, max(a.duration, b.duration) * 0.002)) {
            reasons.insert("dupe_duration_diff")
            strict = false
        }
        if abs(a.aspect / b.aspect - 1) > 0.014 || a.hasOtherTracks || b.hasOtherTracks {
            reasons.insert("dupe_tracks_diff")
            strict = false
        }
        if a.audioLayouts != b.audioLayouts || a.audioLayouts.count > 1 {
            reasons.insert("dupe_audio_diff")
            strict = false
        } else if !a.audioLayouts.isEmpty {
            if let x = a.audioPrint, let y = b.audioPrint, x.count == y.count, !x.isEmpty {
                let differences = zip(x, y).map { abs($0 - $1) }
                if differences.reduce(0, +) / Double(x.count) > 0.038 || (differences.max() ?? 1) > 0.24 {
                    reasons.insert("dupe_audio_diff")
                    strict = false
                } else {
                    reasons.insert("dupe_audio_match")
                }
            } else {
                reasons.insert("dupe_audio_diff")
                strict = false
            }
        }
        if !strict || !a.frames.contains(where: \.detailed) || !b.frames.contains(where: \.detailed) {
            reasons.insert("dupe_video_edit")
            return (.review, reasons)
        }
        return (.versions, reasons)
    }
    private static func keys(_ sample: DuplicateEvidence, video: Bool) -> Set<UInt32> {
        var result = Set<UInt32>()
        // Bands index candidate representatives. A popular flat frame cannot trigger an all-pairs search.
        for frame in sample.frames {
            for hash in [frame.hash, frame.cropHash] {
                for band in 0..<8 {
                    let bits = UInt32((hash >> (8 * band)) & 0xff)
                    result.insert((video ? 1 << 20 : 0) | 1 << 19 | UInt32(band) << 8 | bits)
                }
                for band in 0..<4 {
                    let bits = UInt32((hash >> (16 * band)) & 0xffff)
                    result.insert((video ? 1 << 20 : 0) | UInt32(band) << 16 | bits)
                }
            }
        }
        return result
    }
    private static func signature(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func scan(_ job: RecoveryConfig, progress: (String, Int, Int) -> Void) throws -> DuplicateReport {
        let store = try DuplicateStore(job)
        let media = MediaIndex.read(job.jobURL).items.sorted { $0.id < $1.id }
        var report = DuplicateReport()
        var byHash = [SHA256.Digest: [DuplicateFile]]()
        report.total = media.count
        for (i, item) in media.enumerated() {
            try Task.checkCancellation()
            if let file = try? store.snapshot(item) {
                byHash[file.digest, default: []].append(file)
            } else {
                report.skipped += 1
            }
            progress("dupe_hash", i + 1, media.count)
        }
        let buckets = byHash.values.sorted { $0[0].relative < $1[0].relative }
        byHash.removeAll()
        var contents = [DuplicateContent]()
        for (i, bucket) in buckets.enumerated() {
            try Task.checkCancellation()
            var copies = bucket.sorted { a, b in
                if a.media.isBroken != b.media.isBroken { return !a.media.isBroken }
                if a.media.isThumbnail != b.media.isThumbnail { return !a.media.isThumbnail }
                return a.relative < b.relative
            }
            var evidence = DuplicateEvidence()
            // Identical bytes only need one decoding pass, including for full verification below.
            var triedExtensions = Set<String>()
            for (index, f) in copies.enumerated() {
                guard triedExtensions.insert(f.media.url.pathExtension.lowercased()).inserted else { continue }
                let sample = autoreleasepool {
                    f.media.isVideoFile
                        ? (try? DuplicateProbe.video(f.media)) ?? DuplicateEvidence() : DuplicateProbe.photo(f.media)
                }
                if !sample.frames.isEmpty {
                    evidence = sample
                    copies.swapAt(0, index)
                    break
                }
            }
            if evidence.frames.isEmpty
                || copies[0].media.isVideoFile && evidence.frames.count != DuplicateProbe.fractions.count
            {
                report.visualUnavailable += copies.count
            }
            if evidence.audioLayouts.count == 1 {
                evidence.audioPrint = try? DuplicateProbe.audio(copies[0].media, evidence.duration)
            }
            contents.append(DuplicateContent(copies: copies, sample: evidence))
            progress("dupe_visual", i + 1, buckets.count)
        }
        struct Family: Hashable { let anchor: Int, kind: DuplicateKind }
        var anchors = [UInt32: [Int]]()
        var families = [Family: [Int]]()
        var comparisons = [Int: Set<String>]()
        for i in contents.indices {
            try Task.checkCancellation()
            let content = contents[i]
            let video = content.rep.media.isVideoFile
            let bands = keys(content.sample, video: video)
            var votes = [Int: Int]()
            for key in bands {
                for j in (anchors[key] ?? []).suffix(64) { votes[j, default: 0] += 1 }
            }
            let candidates = votes.keys.sorted { votes[$0] == votes[$1] ? $0 < $1 : votes[$0]! > votes[$1]! }
            var nearest: (Int, Match)?
            for j in candidates.prefix(96) {
                let a = contents[j].sample
                guard let result = video ? matchVideo(a, content.sample) : matchPhoto(a, content.sample) else { continue }
                if nearest == nil || result.0 == .versions { nearest = (j, result) }
                if result.0 == .versions { break }
            }
            if let (j, result) = nearest {
                let family = Family(anchor: j, kind: result.0)
                families[family, default: [j]].append(i)
                comparisons[i] = result.1
            } else {
                for key in bands { anchors[key, default: []].append(i) }
            }
            progress("dupe_visual_groups", i + 1, contents.count)
        }
        let needed = Set(families.values.flatMap { $0 }).union(contents.indices.filter { contents[$0].copies.count > 1 })
        for (step, i) in needed.sorted().enumerated() {
            try Task.checkCancellation()
            let content = contents[i]
            let checked = autoreleasepool { DuplicateProbe.complete(content.rep, content.sample) }
            for k in content.copies.indices {
                contents[i].copies[k].width = content.sample.width
                contents[i].copies[k].height = content.sample.height
                contents[i].copies[k].verified =
                    checked && !content.copies[k].media.isBroken && content.copies[k].media.isCurrentFile
                    && content.copies[k].media.isVideoFile == content.rep.media.isVideoFile
            }
            if content.copies.count > 1 {
                let files = contents[i].copies.sorted(by: DuplicateGroup.preferred)
                report.groups.append(
                    DuplicateGroup(
                        id: "e-" + signature(content.rep.digest), kind: .exact, files: files, evidence: ["dupe_sha"]))
            }
            progress("dupe_integrity", step + 1, needed.count)
        }
        for (family, members) in families {
            let files = members.map { contents[$0].copies.sorted(by: DuplicateGroup.preferred)[0] }.sorted(
                by: DuplicateGroup.preferred)
            var individual = [String: Set<String>]()
            for i in members where i != family.anchor {
                if let file = contents[i].copies.sorted(by: DuplicateGroup.preferred).first {
                    individual[file.id] = comparisons[i]
                }
            }
            let common = individual.values.reduce(individual.values.first ?? []) { $0.intersection($1) }
            report.groups.append(
                DuplicateGroup(
                    id: family.kind.rawValue + "-" + signature(contents[family.anchor].rep.digest), kind: family.kind,
                    files: files, evidence: common, memberEvidence: individual))
        }
        try Task.checkCancellation()
        report.groups.sort { a, b in
            if a.kind != b.kind {
                return DuplicateKind.allCases.firstIndex(of: a.kind)! < DuplicateKind.allCases.firstIndex(of: b.kind)!
            }
            return a.files[0].relative < b.files[0].relative
        }
        return report
    }
}
