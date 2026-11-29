// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import ImageIO

struct PreparedVideo {
    let asset: AVURLAsset
    let excerpt: TransportPreview?
}

enum VideoDecoder {
    private static let transportThumbnails = AsyncWorkLimiter(limit: 1)

    static func isTransport(_ item: RecoveredMedia) -> Bool {
        ["m2ts", "mts", "ts"].contains(item.url.pathExtension.lowercased())
    }

    static func playableAsset(for item: RecoveredMedia) async throws -> AVURLAsset {
        try Task.checkCancellation()
        guard TransportPreview.isCurrent(item) else { throw VideoPreviewError.changed }
        return try await nativeAsset(at: item.url)
    }

    private static func nativeAsset(at url: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        return try await withTaskCancellationHandler {
            guard try await asset.load(.isPlayable), !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                throw VideoPreviewError.unreadable
            }
            try Task.checkCancellation()
            return asset
        } onCancel: {
            asset.cancelLoading()
        }
    }

    private static func frame(of asset: AVURLAsset, maxPixelSize: Int) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        let size = max(1, min(4096, maxPixelSize))
        generator.maximumSize = CGSize(width: size, height: size)
        generator.appliesPreferredTrackTransform = true
        // No duration arithmetic: truncated MPEG streams may report NaN/indefinite.
        return try await withTaskCancellationHandler {
            try await generator.image(at: .zero).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    // A transport stream can report isPlayable without providing a decodable picture.
    // Give native playback first choice, including full-length seeking when available.
    private static func nativeTransport(_ item: RecoveredMedia, pixelSize: Int, checkTimeline: Bool = false) async throws -> (AVURLAsset, CGImage) {
        try await withThrowingTaskGroup(of: (AVURLAsset, CGImage).self) { tasks in
            tasks.addTask {
                let asset = try await playableAsset(for: item)
                let image = try await frame(of: asset, maxPixelSize: pixelSize)
                if checkTimeline { try await verifyTimeline(of: asset) }
                return (asset, image)
            }
            tasks.addTask {
                try await Task.sleep(for: .seconds(4))
                throw VideoPreviewError.timedOut
            }
            defer { tasks.cancelAll() }
            guard let result = try await tasks.next() else { throw CancellationError() }
            return result
        }
    }

    private static func verifyTimeline(of asset: AVURLAsset) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoPreviewError.unreadable }
        if let range = try? await track.load(.timeRange), range.isValid,
           range.duration.isNumeric, range.duration.seconds > 0 { return }
        // Carved streams sometimes expose a still frame and report readyToPlay,
        // then immediately stop at time zero. Test these ambiguous tracks silently.
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        while item.status == .unknown { try await Task.sleep(for: .milliseconds(50)) }
        guard item.status == .readyToPlay else { throw VideoPreviewError.unreadable }
        let start = player.currentTime().seconds
        player.play()
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while ContinuousClock.now < deadline && item.status == .readyToPlay {
            try await Task.sleep(for: .milliseconds(50))
            if player.currentTime().seconds - (start.isFinite ? start : 0) > 0.025 { return }
        }
        throw VideoPreviewError.unreadable
    }

    static func prepare(for item: RecoveredMedia, compatibilityOnly: Bool = false) async throws -> PreparedVideo {
        guard isTransport(item) else { return PreparedVideo(asset: try await playableAsset(for: item), excerpt: nil) }
        if !compatibilityOnly, let (asset, _) = try? await nativeTransport(item, pixelSize: 16, checkTimeline: true) {
            return PreparedVideo(asset: asset, excerpt: nil)
        }
        try Task.checkCancellation()
        let excerpt = try await TransportPreview.render(item, as: .clip)
        let asset = try await nativeAsset(at: excerpt.url)
        _ = try await frame(of: asset, maxPixelSize: 16)
        return PreparedVideo(asset: asset, excerpt: excerpt)
    }

    static func thumbnail(for item: RecoveredMedia, maxPixelSize: Int) async -> CGImage? {
        guard isTransport(item) else {
            guard let asset = try? await playableAsset(for: item) else { return nil }
            return try? await frame(of: asset, maxPixelSize: maxPixelSize)
        }
        if let (_, image) = try? await nativeTransport(item, pixelSize: maxPixelSize) { return image }
        guard !Task.isCancelled, await transportThumbnails.acquire() else { return nil }
        let image = await transportThumbnail(for: item, maxPixelSize: maxPixelSize)
        await transportThumbnails.release()
        return image
    }

    private static func transportThumbnail(for item: RecoveredMedia, maxPixelSize: Int) async -> CGImage? {
        guard let preview = try? await TransportPreview.render(item, as: .thumbnail(maxPixelSize)) else { return nil }
        return withExtendedLifetime(preview) {
            guard let source = CGImageSourceCreateWithURL(preview.url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
    }
}
