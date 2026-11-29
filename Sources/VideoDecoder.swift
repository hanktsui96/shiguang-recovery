// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import ImageIO

struct PreparedVideo {
    let asset: AVURLAsset
    let proxy: TransportPreview?
}

enum VideoDecoder {
    private static let compatibilityThumbnails = AsyncWorkLimiter(limit: 1)

    static func isTransport(_ item: RecoveredMedia) -> Bool {
        MediaIndex.videoDemuxers[item.url.pathExtension.lowercased()] == "mpegts"
    }

    static func playableAsset(for item: RecoveredMedia) async throws -> AVURLAsset {
        try Task.checkCancellation()
        guard item.isCurrentFile else { throw VideoPreviewError.changed }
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

    // Some older containers report isPlayable even when the picture cannot decode.
    private static func checkedNative(_ item: RecoveredMedia, pixelSize: Int, checkTimeline: Bool = false) async throws -> (AVURLAsset, CGImage) {
        try await withThrowingTaskGroup(of: (AVURLAsset, CGImage).self) { tasks in
            tasks.addTask {
                let asset = try await playableAsset(for: item)
                let image = try await frame(of: asset, maxPixelSize: pixelSize)
                if checkTimeline {
                    let ext = item.url.pathExtension.lowercased()
                    try await verifyTimeline(of: asset, testPlayback: !["mp4", "m4v"].contains(ext))
                }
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

    private static func verifyTimeline(of asset: AVURLAsset, testPlayback: Bool) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoPreviewError.unreadable }
        if !testPlayback, let range = try? await track.load(.timeRange), range.isValid,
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
            if player.currentTime().seconds - (start.isFinite ? start : 0) > 0.10 { return }
        }
        throw VideoPreviewError.unreadable
    }

    static func prepare(for item: RecoveredMedia, compatibilityOnly: Bool = false) async throws -> PreparedVideo {
        guard item.isCurrentFile else { throw VideoPreviewError.changed }
        if !compatibilityOnly, let (asset, _) = try? await checkedNative(item, pixelSize: 16, checkTimeline: true) {
            return PreparedVideo(asset: asset, proxy: nil)
        }
        try Task.checkCancellation()
        var copy: TransportPreview?
        if !isTransport(item), item.size <= TransportPreview.fullInputLimit {
            do { copy = try await TransportPreview.render(item, as: .movie) }
            catch VideoPreviewError.unreadable { }
            catch VideoPreviewError.timedOut { }
        }
        let proxy: TransportPreview
        if let copy { proxy = copy }
        else { proxy = try await TransportPreview.render(item, as: .clip) }
        let asset = try await nativeAsset(at: proxy.url)
        _ = try await frame(of: asset, maxPixelSize: 16)
        return PreparedVideo(asset: asset, proxy: proxy)
    }

    static func thumbnail(for item: RecoveredMedia, maxPixelSize: Int) async -> CGImage? {
        if let (_, image) = try? await checkedNative(item, pixelSize: maxPixelSize) { return image }
        guard !Task.isCancelled, await compatibilityThumbnails.acquire() else { return nil }
        let image = await compatibilityThumbnail(for: item, maxPixelSize: maxPixelSize)
        await compatibilityThumbnails.release()
        return image
    }

    private static func compatibilityThumbnail(for item: RecoveredMedia, maxPixelSize: Int) async -> CGImage? {
        guard let preview = try? await TransportPreview.render(item, as: .thumbnail(maxPixelSize)) else { return nil }
        return withExtendedLifetime(preview) {
            guard let source = CGImageSourceCreateWithURL(preview.url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
    }
}
