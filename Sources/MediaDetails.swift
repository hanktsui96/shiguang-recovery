// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation

struct MediaDetails {
    var date: String?
    var dateSource: String?
    var pixels: String?
    var seconds: Double?
    var longSide: Int?

    init(photo: PhotoFacts? = nil, video: VideoFacts? = nil) {
        date = photo?.date ?? video?.date
        dateSource = photo?.dateSource ?? video?.dateSource
        if let photo, photo.width > 0, photo.height > 0 {
            pixels = "\(photo.width) × \(photo.height)"
            longSide = max(photo.width, photo.height)
        }
    }

    var dateLabel: String {
        dateSource == "TIFF.DateTime" || dateSource == "Exif.DateTimeDigitized" ? "embedded_date" : "capture_date"
    }
    var duration: String? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds < Double(Int32.max) else { return nil }
        if seconds < 1 { return String(format: "0:00.%d", Int(seconds * 10)) }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // Inspect the recovered original only. A converted preview has its own date,
    // dimensions and duration and must never supply the file's information.
    static func read(_ item: RecoveredMedia, photo: PhotoFacts?, video: VideoFacts?) async -> MediaDetails {
        guard !Task.isCancelled, item.isCurrentFile else { return MediaDetails() }
        if item.kind == .photo { return MediaDetails(photo: photo ?? PhotoCatalog.inspect(item)) }
        var details = MediaDetails(video: video)
        if video == nil { details = MediaDetails(video: await VideoCatalog.inspect(item)) }
        guard !Task.isCancelled else { return details }
        let asset = AVURLAsset(url: item.url)
        return await withTaskCancellationHandler {
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return details }
            if let size = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) {
                let rect = CGRect(origin: .zero, size: size).applying(transform)
                if rect.width.isFinite, rect.height.isFinite, (1...1_000_000).contains(rect.width), (1...1_000_000).contains(rect.height) {
                    details.pixels = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
                }
            }
            if VideoDecoder.isTransport(item) {
                if let range = try? await track.load(.timeRange), range.isValid { details.seconds = range.duration.seconds }
            } else {
                details.seconds = try? await asset.load(.duration).seconds
            }
            return details
        } onCancel: { asset.cancelLoading() }
    }
}
