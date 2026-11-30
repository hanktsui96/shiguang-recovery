// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

enum VideoPreviewError: Error {
    case changed, decoderMissing, unreadable, timedOut
}

/// A private playback copy or thumbnail. The player owns its lifetime.
final class TransportPreview {
    enum Output {
        case movie
        case clip(start: Int)
        case thumbnail(Int)
    }

    static let clipSeconds = 20
    static let fullInputLimit = 128 * 1024 * 1024
    private static let fullOutputLimit = 96 * 1024 * 1024
    static var decoderURL: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }.map { URL(fileURLWithPath: $0) }
    }

    let url: URL
    let excerptStart: Int?
    var isExcerpt: Bool { excerptStart != nil }
    private let folder: URL
    private init(output: Output) throws {
        let filename: String
        switch output {
        case .movie: excerptStart = nil; filename = "preview.mp4"
        case .clip(let start): excerptStart = start; filename = "preview.mp4"
        case .thumbnail: excerptStart = nil; filename = "frame.jpg"
        }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shiguang-preview-" + UUID().uuidString, isDirectory: true)
        url = folder.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    // Bound the bytes that a decoder can inspect, including while probing malformed streams.
    // An open descriptor also prevents a symlink swap from redirecting the read.
    private static func copyPrefix(of item: RecoveredMedia, to url: URL, limit: Int) throws {
        let fd = open(item.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw VideoPreviewError.changed }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var initial = stat()
        guard fstat(fd, &initial) == 0, item.matchesFile(initial) else { throw VideoPreviewError.changed }
        let outputFD = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw VideoPreviewError.unreadable }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        defer { try? output.close() }
        var remaining = Int(min(item.size, Int64(limit)))
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: min(remaining, 512 * 1024)), !data.isEmpty else { throw VideoPreviewError.changed }
            try output.write(contentsOf: data)
            remaining -= data.count
        }
        var current = stat()
        guard lstat(item.url.path, &current) == 0, initial.st_dev == current.st_dev,
              initial.st_ino == current.st_ino, item.matchesFile(current) else { throw VideoPreviewError.changed }
    }

    private static func convert(with decoder: URL, input: URL, formats: String, output: URL, options: [String], timeout: Duration) async throws -> Bool {
        try Task.checkCancellation()
        let reader = try FileHandle(forReadingFrom: input)
        defer { try? reader.close() }
        let process = Process()
        process.executableURL = decoder
        // Seekable stdin handles AVI indexes and end-of-file QuickTime metadata. Only
        // the private input descriptor is available, including to nested demuxers.
        let inputOptions = formats == "mpegts" ? ["-protocol_whitelist", "pipe", "-f", "mpegts", "-i", "pipe:0"]
            : ["-protocol_whitelist", "fd", "-format_whitelist", formats, "-i", "fd:"]
        process.arguments = ["-nostdin", "-nostats", "-v", "error", "-y", "-fflags", "+genpts+discardcorrupt",
                             "-probesize", "8388608", "-analyzeduration", "3000000", "-threads", "2"] + inputOptions +
                            ["-map", "0:v:0", "-sn", "-dn",
                             "-map_metadata", "-1", "-filter_threads", "1"] + options + [output.path]
        process.standardInput = reader
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while process.isRunning {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw VideoPreviewError.timedOut }
            try await Task.sleep(for: .milliseconds(70))
        }
        try Task.checkCancellation()
        return process.terminationStatus == 0
    }

    static func render(_ item: RecoveredMedia, as output: Output) async throws -> TransportPreview {
        try Task.checkCancellation()
        guard item.isCurrentFile else { throw VideoPreviewError.changed }
        guard let decoder = decoderURL else { throw VideoPreviewError.decoderMissing }
        guard var formats = MediaIndex.videoDemuxers[item.url.pathExtension.lowercased()] else { throw VideoPreviewError.unreadable }
        // PhotoRec 7.2 can name RIFF/CDXA files .avi, including VCD tracks.
        if formats == "avi", MediaIndex.isVCD(item.url) { formats = "mpeg,mpegvideo" }
        let video: Bool
        let inputLimit: Int
        let deadline: Duration
        let options: [String]
        switch output {
        case .movie, .clip:
            video = true
            let caps: [String]
            let outputLimit: Int
            if case .clip(let start) = output {
                // Output-side seek works even when the private copy contains only the ASF prefix.
                caps = (start > 0 ? ["-ss", String(start)] : []) + ["-t", String(clipSeconds)]
                inputLimit = start > 0 ? 48 * 1024 * 1024 : 32 * 1024 * 1024
                outputLimit = 12 * 1024 * 1024; deadline = .seconds(30)
            } else {
                guard item.size <= fullInputLimit else { throw VideoPreviewError.unreadable }
                caps = []; inputLimit = fullInputLimit; outputLimit = fullOutputLimit; deadline = .seconds(30)
            }
            options = caps + ["-vf", "scale=w='min(960,iw)':h='min(540,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
                       "-fps_mode", "vfr", "-c:v", "libx264", "-threads", "2", "-preset", "veryfast", "-crf", "22",
                       "-pix_fmt", "yuv420p", "-fs", String(outputLimit), "-movflags", "+faststart", "-f", "mp4"]
        case .thumbnail(let requested):
            video = false; inputLimit = 8 * 1024 * 1024; deadline = .seconds(8)
            let size = max(2, min(4096, requested))
            options = ["-an", "-frames:v", "1", "-vf", "scale=w='min(\(size),iw)':h='min(\(size),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
                       "-c:v", "mjpeg", "-threads", "1", "-q:v", "3", "-f", "image2", "-update", "1"]
        }
        let preview = try TransportPreview(output: output)
        let input = preview.folder.appendingPathComponent("input")
        defer { try? FileManager.default.removeItem(at: input) }
        try copyPrefix(of: item, to: input, limit: inputLimit)
        let audio = video ? ["-map", "0:a:0?", "-c:a", "aac", "-ac", "2", "-b:a", "128k"] : []
        var converted = try await convert(with: decoder, input: input, formats: formats, output: preview.url, options: audio + options, timeout: deadline)
        if !converted && video && item.isCurrentFile {
            // A damaged audio track can still accompany decodable video.
            converted = try await convert(with: decoder, input: input, formats: formats, output: preview.url, options: ["-an"] + options, timeout: deadline)
        }
        guard item.isCurrentFile else { throw VideoPreviewError.changed }
        guard converted, let bytes = try preview.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else { throw VideoPreviewError.unreadable }
        if case .movie = output, bytes >= fullOutputLimit - 1024 * 1024 { throw VideoPreviewError.unreadable }
        return preview
    }
}
