// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import CryptoKit
import ImageIO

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
        try await checkTracks(asset)
    }
    static func checkTracks(_ asset: AVURLAsset) async throws {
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

    static func checkTransport(in folder: URL, base: URL) async throws {
        guard let decoder = TransportPreview.decoderURL else {
            print("SKIP: optional local FFmpeg transport preview checks")
            return
        }
        let file = folder.appendingPathComponent("camera.m2ts")
        let maker = Process()
        maker.executableURL = decoder
        maker.arguments = ["-nostdin", "-v", "error", "-stream_loop", "-1", "-i", base.path,
                           "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "23",
                           "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "ac3",
                           "-mpegts_m2ts_mode", "1", "-f", "mpegts", file.path]
        try maker.run(); maker.waitUntilExit()
        precondition(maker.terminationStatus == 0)
        let media = try item(file, kind: .video)
        let before = try digest(file)
        try await checkPlayback(try await VideoDecoder.prepare(for: media))
        let thumbnail = await VideoDecoder.thumbnail(for: media, maxPixelSize: 120)
        precondition(thumbnail != nil && max(thumbnail!.width, thumbnail!.height) <= 120)
        let still = try await TransportPreview.render(media, as: .thumbnail(120))
        let image = CGImageSourceCreateWithURL(still.url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        precondition(image?.width == 120 && image?.height == 90)
        let directory = try await checkedExcerpt(media)
        precondition(!FileManager.default.fileExists(atPath: directory.path))
        let after = try digest(file)
        precondition(after == before)
        var stale = media; stale.size += 1
        do {
            _ = try await VideoDecoder.prepare(for: stale)
            throw RecoveryError("Stale transport stream accepted")
        } catch VideoPreviewError.changed {}
        let link = folder.appendingPathComponent("link.mts")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        var linked = media; linked.url = link
        do {
            _ = try await VideoDecoder.prepare(for: linked)
            throw RecoveryError("Linked transport stream accepted")
        } catch VideoPreviewError.changed {}
        let broken = folder.appendingPathComponent("broken.ts")
        try Data(repeating: 0x47, count: 4096).write(to: broken)
        do {
            _ = try await VideoDecoder.prepare(for: item(broken, kind: .video))
            throw RecoveryError("Empty transport stream accepted")
        } catch VideoPreviewError.unreadable {}
        print("PASS: transport thumbnails, bounded playable clip with audio, temporary cleanup, unchanged original, stale/link/invalid inputs")
    }

    static func checkPlayback(_ video: PreparedVideo) async throws {
        let item = AVPlayerItem(asset: video.asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil); withExtendedLifetime(video) {} }
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while item.status == .unknown && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        guard item.status == .readyToPlay else { throw RecoveryError("Preview player did not become ready") }
        let start = player.currentTime().seconds
        player.play()
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if player.currentTime().seconds - (start.isFinite ? start : 0) > 0.1 { return }
        }
        throw RecoveryError("Preview had a frame but the player did not advance")
    }

    static func checkedExcerpt(_ media: RecoveredMedia) async throws -> URL {
        let video = try await VideoDecoder.prepare(for: media, compatibilityOnly: true)
        guard let excerpt = video.excerpt else { throw RecoveryError("Expected a preview clip") }
        let duration = try await video.asset.load(.duration).seconds
        let audio = try await video.asset.loadTracks(withMediaType: .audio)
        precondition((19...20.2).contains(duration) && !audio.isEmpty)
        try await checkTracks(video.asset)
        return excerpt.url.deletingLastPathComponent()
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
        let photoInfo = await MediaDetails.read(photo, photo: nil, video: nil)
        precondition(photoInfo.date == nil && photoInfo.pixels != nil, "Missing EXIF dates must stay unknown")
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
        let videoInfo = await MediaDetails.read(video, photo: nil, video: nil)
        precondition(videoInfo.date == "2015-12-31" && videoInfo.pixels == "320 × 240" && videoInfo.duration != nil)
        print("PASS: inspector reads the recovered media's pixels, original recording date and video duration")
        let broken = temporary.appendingPathComponent("fragment.mpg")
        try Data([0, 0, 1, 0xba, 0]).write(to: broken)
        let fragment = try item(broken, kind: .video)
        var accepted = false
        do { _ = try await VideoDecoder.playableAsset(for: fragment); accepted = true } catch {}
        precondition(!accepted, "Invalid MPEG accepted")
        let brokenThumbnail = await VideoDecoder.thumbnail(for: fragment, maxPixelSize: 340)
        precondition(brokenThumbnail == nil)
        try await checkTransport(in: temporary, base: video.url)
        print("PASS: bounded image/video thumbnails, video decoding, broken MPEG rejection, symlink and stale-file checks")
    }
}
