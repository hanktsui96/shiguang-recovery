// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation

enum VideoDecoder {
    static func playableAsset(for item: RecoveredMedia) async throws -> AVURLAsset {
        try Task.checkCancellation()
        guard PhotoDecoder.isCurrentFile(item) else { throw RecoveryError("Media file changed or unavailable") }
        let asset = AVURLAsset(url: item.url)
        return try await withTaskCancellationHandler {
            guard try await asset.load(.isPlayable), !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                throw RecoveryError("Video is incomplete or unsupported")
            }
            try Task.checkCancellation()
            return asset
        } onCancel: {
            asset.cancelLoading()
        }
    }

    static func thumbnail(for item: RecoveredMedia, maxPixelSize: Int) async -> CGImage? {
        guard let asset = try? await playableAsset(for: item) else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        let size = max(1, min(4096, maxPixelSize))
        generator.maximumSize = CGSize(width: size, height: size)
        generator.appliesPreferredTrackTransform = true
        // No duration arithmetic: truncated MPEG streams may report NaN/indefinite.
        return await withTaskCancellationHandler {
            try? await generator.image(at: .zero).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}
