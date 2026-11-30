// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import ImageIO

struct PreparedVideo {
    let asset: AVURLAsset
    let proxy: TransportPreview?
    let initialTime: CMTime?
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

    static func frame(of asset: AVURLAsset, maxPixelSize: Int) async throws -> CGImage {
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
        let windowsMedia = MediaIndex.videoDemuxers[item.url.pathExtension.lowercased()] == "asf"
        if !compatibilityOnly, !windowsMedia, let (asset, _) = try? await checkedNative(item, pixelSize: 16, checkTimeline: true) {
            return PreparedVideo(asset: asset, proxy: nil, initialTime: nil)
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
        else { proxy = try await TransportPreview.render(item, as: .clip(start: 0)) }
        let asset = try await nativeAsset(at: proxy.url)
        let first = try await frame(of: asset, maxPixelSize: windowsMedia ? 128 : 16)
        guard windowsMedia, !hasVisibleDetail(first) else {
            return PreparedVideo(asset: asset, proxy: proxy, initialTime: nil)
        }
        if let start = try await visibleStart(in: asset) {
            return PreparedVideo(asset: asset, proxy: proxy, initialTime: start)
        }
        if proxy.isExcerpt,
           let later = try? await TransportPreview.render(item, as: .clip(start: TransportPreview.clipSeconds)),
           let laterAsset = try? await nativeAsset(at: later.url) {
            let first = try? await frame(of: laterAsset, maxPixelSize: 128)
            let start = first.map(hasVisibleDetail) == true ? CMTime.zero : try await visibleStart(in: laterAsset)
            if let start { return PreparedVideo(asset: laterAsset, proxy: later, initialTime: start) }
        }
        // Intentional dark footage remains playable even without a brighter sample.
        try Task.checkCancellation()
        return PreparedVideo(asset: asset, proxy: proxy, initialTime: nil)
    }

    private static func hasVisibleDetail(_ image: CGImage) -> Bool {
        let width = 40, height = 24
        var luma = [UInt8](repeating: 0, count: width * height)
        let rendered = luma.withUnsafeMutableBytes { buffer -> Bool in
            guard let raster = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            raster.interpolationQuality = .low
            raster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return false }
        var bright = 0, total = 0
        for value in luma {
            if value > 34 { bright += 1 }
            total += Int(value)
        }
        return bright >= luma.count / 20 && total >= 8 * luma.count
    }

    private static func visibleStart(in asset: AVURLAsset) async throws -> CMTime? {
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0.4 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 128, height: 128)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 100, timescale: 600)
        return try await withTaskCancellationHandler {
            func visibleFrame(at second: Double) async -> CMTime? {
                let requested = CMTime(seconds: second, preferredTimescale: 600)
                guard let frame = try? await generator.image(at: requested),
                      frame.actualTime.isNumeric, hasVisibleDetail(frame.image) else { return nil }
                return frame.actualTime
            }
            let lastSample = min(40, duration - 0.2)
            let times = [0.5, 1, 2, 4, 7, 10, 13, 16, 19, 23, 28, 34].filter { $0 < lastSample } + [lastSample]
            var lastDark = 0.0
            for second in times {
                try Task.checkCancellation()
                if var visible = await visibleFrame(at: second) {
                    for _ in 0..<4 where visible.seconds - lastDark > 0.18 {
                        try Task.checkCancellation()
                        let middle = (lastDark + visible.seconds) / 2
                        if let frame = await visibleFrame(at: middle) { visible = frame }
                        else { lastDark = middle }
                    }
                    return visible
                }
                lastDark = second
            }
            try Task.checkCancellation()
            return nil
        } onCancel: { generator.cancelAllCGImageGeneration() }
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
