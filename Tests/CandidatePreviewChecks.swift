// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import CryptoKit
import Foundation

@main enum CandidatePreviewChecks {
    static func main() async throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let jpg = try Data(contentsOf: fixtures.appendingPathComponent("sample.jpg"))
        let mp4 = try Data(contentsOf: fixtures.appendingPathComponent("sample.mp4"))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }

        var disk = Data(count: 2 * 1024 * 1024)
        func add(_ data: Data, file: String, start: Int) -> RecoveryCandidate {
            let split = data.count / 2, second = start + 256 * 1024
            disk.replaceSubrange(start..<(start + split), with: data.prefix(split))
            disk.replaceSubrange(second..<(second + data.count - split), with: data.dropFirst(split))
            let length = min(data.count, 4096), tail = data.count - length
            let window = Data(data.prefix(length)) + data.subdata(in: (tail / 2)..<(tail / 2 + length)) + data.suffix(length)
            let sample = SHA256.hash(data: window).map { String(format: "%02x", $0) }.joined()
            return RecoveryCandidate(name: file, size: Int64(data.count), time: 0, sample: sample, digest: "",
                                     runs: [.init(offset: Int64(start), length: Int64(split)),
                                            .init(offset: Int64(second), length: Int64(data.count - split))])
        }
        let photoItem = add(jpg, file: "sample.jpg", start: 8192)
        let videoItem = add(mp4, file: "sample.mp4", start: 1024 * 1024)
        let image = base.appendingPathComponent("source.img")
        try disk.write(to: image)
        let config = RecoveryConfig(id: UUID().uuidString, createdAt: Date(), ownerUID: getuid(),
                                    source: try RecoverySource.image(image), jobPath: base.path, photos: true, videos: true,
                                    keepBroken: false, catalogOnly: true)
        let service = CandidatePreviewAccess()
        let photo = try await service.preview(photoItem, config: config, disk: nil)
        guard case .photo(let imagePreview) = photo else { preconditionFailure("Missing photo preview") }
        precondition(imagePreview.size.width > 0 && imagePreview.size.height > 0)
        let miniPhoto = await service.thumbnail(photoItem, config: config, disk: nil)
        precondition(miniPhoto != nil)
        let movie = try await service.preview(videoItem, config: config, disk: nil)
        guard case .video(let loader) = movie else { preconditionFailure("Missing video preview") }
        let duration = try await loader.asset.load(.duration)
        precondition(duration.seconds > 0)
        let miniVideo = await service.thumbnail(videoItem, config: config, disk: nil)
        precondition(miniVideo != nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: base.path)
        let original = try Data(contentsOf: image)
        precondition(files == ["source.img"] && original == disk)
        print("PASS: candidate photo and movie preview/thumbnail from fragmented raw ranges, with no exported file or source modification")
    }
}
