// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

@main struct DuplicateChecks {
    static func require(_ ok: Bool, _ label: String) throws {
        guard ok else { throw RecoveryError("FAIL " + label) }
    }
    static func rejects(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw RecoveryError("FAIL " + label)
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let job = try JobFiles.read(RecoveryConfig.self, from: root.appendingPathComponent("工作設定.json"))
        let store = try DuplicateStore(job)
        let fm = FileManager.default
        let result = try DuplicateAnalysis.scan(job) { _, _, _ in }
        func group(_ kind: DuplicateKind, _ names: String...) throws -> DuplicateGroup {
            guard
                let g = result.groups.first(where: { g in
                    g.kind == kind && Set(names).isSubset(of: Set(g.files.map { $0.media.name }))
                })
            else { throw RecoveryError("Missing group \(kind) \(names)") }
            return g
        }
        try require(result.total == 15 && result.skipped == 0, "all 15 fixture media, external symlink ignored")
        let exact = try group(.exact, "f01-master.png", "f02-copy.png")
        let photo = try group(.versions, "f01-master.png", "f03-small.jpg")
        let movie = try group(.versions, "f10-master.mp4", "f12-small.mp4")
        _ = try group(.exact, "f10-master.mp4", "f11-copy.mp4")
        try require(
            photo.recommended?.width == 320 && photo.recommended?.height == 240
                && photo.files.contains { $0.width == 160 && $0.verified }, "prefer full readable still")
        let large = try group(.versions, "f01-master.png", "f08-damaged-large.png")
        try require(
            large.recommended?.width == 320 && large.files.contains { $0.width == 640 && !$0.verified },
            "reject higher-resolution truncated still")
        try require(
            movie.recommended?.width == 320 && movie.recommended?.height == 180 && movie.files.last?.height == 90,
            "prefer full readable video")
        try require(
            try group(.exact, "f06-broken.png", "f07-broken-copy.png").recommended == nil,
            "damaged exact files have no recommendation")
        for name in ["f04-burst.png", "f05-crop.jpg"] { _ = try group(.review, "f01-master.png", name) }
        for (name, reason) in [
            ("f13-dub.mp4", "dupe_audio_diff"), ("f14-cut.mp4", "dupe_duration_diff"),
            ("f15-caption.mp4", "dupe_tracks_diff"), ("f16-burned.mp4", "dupe_video_edit"),
        ] {
            let g = try group(.review, "f10-master.mp4", name)
            let id = g.files.first { $0.media.name == name }!.id
            try require(g.memberEvidence[id]?.contains(reason) == true, "specific evidence for " + name)
            try require(
                !result.groups.contains { $0.kind == .versions && $0.files.contains { $0.id == id } },
                "ambiguous version labelled manual")
        }
        print(
            "PASS SHA-256, full-frame photo alignment, scaled/transcoded video, three audio samples, five video samples, burst, crop, burned and soft captions, soundtrack and cut, truncated image"
        )
        let keep = exact.files[0]
        let copy = exact.files[1]
        let image = URL(fileURLWithPath: job.source.imagePath!)
        let originalImage = try Data(contentsOf: image)
        let originalFile = try Data(contentsOf: keep.media.url)
        try rejects("cannot stage the keeper") { try store.stage(exact, keep: keep.id, move: [keep.id], reviewed: true) }
        let rejected = try group(.exact, "f06-broken.png", "f07-broken-copy.png")
        try rejects("cannot keep corrupt file") {
            try store.stage(rejected, keep: rejected.files[0].id, move: [rejected.files[1].id], reviewed: true)
        }
        let high = photo.files[0]
        let low = photo.files.first { $0.media.name == "f03-small.jpg" }!
        try rejects("mandatory human review") { try store.stage(photo, keep: low.id, move: [high.id], reviewed: false) }
        try store.stage(photo, keep: low.id, move: [high.id], reviewed: true)
        try require(
            fm.fileExists(atPath: low.media.url.path) && !fm.fileExists(atPath: high.media.url.path),
            "manual keeper override")
        try DuplicateStore(job).restore([high.id])
        try store.stage(exact, keep: keep.id, move: [copy.id], reviewed: false)
        try require(try DuplicateStore(job).staged() == [copy.id], "staged duplicates rediscovered after restart")
        try require(!MediaIndex.read(root).items.contains { $0.id == copy.media.id }, "staged file hidden from gallery")
        try Data("collision".utf8).write(to: copy.media.url)
        try rejects("restore collision") { try store.restore([copy.id]) }
        try require(
            try Data(contentsOf: copy.media.url) == Data("collision".utf8) && store.staged() == [copy.id],
            "both files after collision")
        try fm.removeItem(at: copy.media.url)  // synthetic collision only
        try store.restore([copy.id])
        try require(try Data(contentsOf: copy.media.url) == originalFile && store.staged().isEmpty, "lossless restore")
        // Exchange bytes while preserving size and mtime; rehash still refuses the stale decision.
        var counter = originalFile
        counter[counter.count / 2] ^= 1
        try counter.write(to: copy.media.url)
        try fm.setAttributes([.modificationDate: copy.media.modified], ofItemAtPath: copy.media.url.path)
        try rejects("changed duplicate") { try store.stage(exact, keep: keep.id, move: [copy.id], reviewed: true) }
        try require(try Data(contentsOf: keep.media.url) == originalFile && store.staged().isEmpty, "keeper still intact")
        let outside = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-outside.jpg")
        let outsideBytes = try Data(contentsOf: outside)
        try rejects("no outside file") { _ = try store.snapshot(MediaIndex.recoveredFile(at: outside)!) }
        let linked = root.appendingPathComponent("recup_dir.1/f90-symlink.jpg")
        let forged = RecoveredMedia(
            url: linked, size: Int64(outsideBytes.count), modified: Date(), kind: .photo, isThumbnail: false, isBroken: false
        )
        try rejects("symlink rejected") { _ = try store.snapshot(forged) }
        let hop = root.appendingPathComponent("recup_dir.2")
        try fm.createSymbolicLink(at: hop, withDestinationURL: outside.deletingLastPathComponent())
        var escaped = MediaIndex.recoveredFile(at: outside)!
        escaped.url = hop.appendingPathComponent(outside.lastPathComponent)
        try rejects("linked ancestor refused") { _ = try store.snapshot(escaped) }
        try rejects("traversal refused") { try store.restore(["recup_dir.1/../../fixture.img"]) }
        let hard = root.appendingPathComponent("recup_dir.1/f99-source.png")
        try fm.linkItem(at: image, to: hard)
        try rejects("original image hardlink refused") { _ = try store.snapshot(MediaIndex.recoveredFile(at: hard)!) }
        try JobFiles.prepareLock(job)
        let fd = open(try JobFiles.lockURL(job).path, O_RDWR)
        guard fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryError("could not take fixture worker lock") }
        defer { close(fd) }
        try rejects("worker lock respected") { try store.stage(photo, keep: low.id, move: [high.id], reviewed: true) }
        try require(
            try Data(contentsOf: image) == originalImage && Data(contentsOf: outside) == outsideBytes,
            "source and outside file untouched")
        let disk = RecoveryDisk(
            device: "disk5", mediaName: "Synthetic", size: 2000, blockSize: 512, partitionUUIDs: ["a1"], volumes: [],
            spansMultipleDisks: false)
        var renumbered = disk
        renumbered.device = "disk8"
        renumbered.partitionUUIDs = ["A1"]
        try rejects("renumbered source disk is protected") {
            try DuplicateStore.checkOutput(source: disk, volumes: ["disk8"], mounted: ["disk8"], external: [renumbered])
        }
        try rejects("source disk cannot be a destination") {
            try DuplicateStore.checkOutput(source: disk, volumes: ["disk5"], mounted: ["disk5"], external: [disk])
        }
        renumbered.partitionUUIDs = ["b2"]
        try DuplicateStore.checkOutput(source: disk, volumes: ["disk8"], mounted: ["disk8"], external: [renumbered])
        try rejects("remounted result disk rejected") {
            try DuplicateStore.checkOutput(source: disk, volumes: ["disk8"], mounted: ["disk5"], external: [renumbered])
        }
        var wrong = job
        wrong.source = RecoverySource(
            disk: RecoveryDisk(
                device: "disk9999", mediaName: "Fixture", size: 1, blockSize: 512,
                partitionUUIDs: [], volumes: [], spansMultipleDisks: false))
        try rejects("source-disk change fails closed") { try DuplicateStore(wrong).restore([copy.id]) }
        let aborted = Task.detached { try DuplicateAnalysis.scan(job) { _, _, _ in } }
        aborted.cancel()
        do {
            _ = try await aborted.value
            throw RecoveryError("cancelled scan completed")
        } catch is CancellationError {}
        print(
            "PASS manual keeper override, confirmation gate, restart/restore, collision, stale bytes, last copy, source image, symlinks, changed job, worker lock, cancellation"
        )
    }
}
