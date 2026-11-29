// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import CryptoKit

@main enum MediaChecks {
    static func item(_ url: URL, kind: MediaKind) throws -> RecoveredMedia {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return RecoveredMedia(url: url, size: Int64(values.fileSize!), modified: values.contentModificationDate!, kind: kind, isThumbnail: false, isBroken: false)
    }
    static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize()
    }
    static func checkVideo(_ media: RecoveredMedia) async throws {
        let asset = try await VideoDecoder.playableAsset(for: media)
        guard let image = await VideoDecoder.thumbnail(for: media, maxPixelSize: 340) else { throw RecoveryError("No decoded video frame") }
        precondition(max(image.width, image.height) <= 340)
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
            let reader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = type == .video ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : [AVFormatIDKey: kAudioFormatLinearPCM]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            precondition(reader.canAdd(output)); reader.add(output)
            guard reader.startReading(), output.copyNextSampleBuffer() != nil else { throw RecoveryError("Track did not decode") }
            reader.cancelReading()
        }
    }
    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 4 && args[1] == "--private-inputs" {
            let rawPaths = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            let videoPaths = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
            for path in rawPaths.prefix(12) {
                let media = try item(URL(fileURLWithPath: path), kind: .photo)
                let before = try digest(media.url)
                precondition(PhotoDecoder.properties(for: media) != nil)
                guard let thumbnail = await PhotoRenderer.shared.thumbnail(for: media, maxPixelSize: 340),
                      let enlarged = await PhotoRenderer.shared.thumbnail(for: media, maxPixelSize: 2400) else { throw RecoveryError("RAW did not decode") }
                precondition(max(thumbnail.width, thumbnail.height) <= 340 && max(enlarged.width, enlarged.height) <= 2400)
                let after = try digest(media.url)
                precondition(after == before, "RAW content changed")
            }
            for path in videoPaths.prefix(3) {
                let media = try item(URL(fileURLWithPath: path), kind: .video)
                let before = try digest(media.url)
                try await checkVideo(media)
                let after = try digest(media.url)
                precondition(after == before, "Video content changed")
            }
            print("PASS: 12 local Sony RAW files, small/enlarged decode; 3 local MPEG videos, decoded video/audio samples; all hashes unchanged")
            return
        }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let photo = try item(folder.appendingPathComponent("sample.jpg"), kind: .photo)
        let hash = try digest(photo.url)
        let thumbnail = PhotoDecoder.thumbnail(for: photo, maxPixelSize: 120)
        precondition(thumbnail?.width == 120 && thumbnail?.height == 90)
        let after = try digest(photo.url)
        precondition(after == hash)
        var stale = photo; stale.size += 1
        precondition(PhotoDecoder.thumbnail(for: stale, maxPixelSize: 120) == nil)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let link = temporary.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: photo.url)
        var linked = photo; linked.url = link
        precondition(PhotoDecoder.thumbnail(for: linked, maxPixelSize: 120) == nil)
        let video = try item(folder.appendingPathComponent("sample.mp4"), kind: .video)
        try await checkVideo(video)
        let broken = temporary.appendingPathComponent("fragment.mpg")
        try Data([0, 0, 1, 0xba, 0]).write(to: broken)
        let fragment = try item(broken, kind: .video)
        var accepted = false
        do { _ = try await VideoDecoder.playableAsset(for: fragment); accepted = true } catch {}
        precondition(!accepted, "Invalid MPEG accepted")
        let brokenThumbnail = await VideoDecoder.thumbnail(for: fragment, maxPixelSize: 340)
        precondition(brokenThumbnail == nil)
        print("PASS: bounded image/video thumbnails, video decoding, broken MPEG rejection, symlink and stale-file checks")
    }
}
