// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

enum VideoPreviewError: Error {
    case changed, decoderMissing, unreadable, timedOut
}

/// A short local proxy or a single frame. Its files live as long as the player needs them.
final class TransportPreview {
    enum Output {
        case clip
        case thumbnail(Int)
    }

    static let clipSeconds = 20
    static var decoderURL: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }.map { URL(fileURLWithPath: $0) }
    }

    let url: URL
    private let folder: URL
    private init(clip: Bool) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shiguang-preview-" + UUID().uuidString, isDirectory: true)
        url = folder.appendingPathComponent(clip ? "preview.mp4" : "frame.jpg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func matches(_ info: stat, _ item: RecoveredMedia) -> Bool {
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_size == item.size &&
            abs(modified - item.modified.timeIntervalSince1970) < 0.002
    }

    static func isCurrent(_ item: RecoveredMedia) -> Bool {
        var info = stat()
        return lstat(item.url.path, &info) == 0 && matches(info, item)
    }

    // Bound the bytes that a decoder can inspect, including while probing malformed streams.
    // An open descriptor also prevents a symlink swap from redirecting the read.
    private static func copyPrefix(of item: RecoveredMedia, to url: URL, limit: Int) throws {
        let fd = open(item.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw VideoPreviewError.changed }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var initial = stat()
        guard fstat(fd, &initial) == 0, matches(initial, item) else { throw VideoPreviewError.changed }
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
              initial.st_ino == current.st_ino, matches(current, item) else { throw VideoPreviewError.changed }
    }

    private static func convert(with decoder: URL, input: URL, output: URL, options: [String], timeout: Duration) async throws -> Bool {
        try Task.checkCancellation()
        let reader = try FileHandle(forReadingFrom: input)
        defer { try? reader.close() }
        let process = Process()
        process.executableURL = decoder
        process.arguments = ["-nostdin", "-nostats", "-v", "error", "-y", "-fflags", "+genpts+discardcorrupt",
                             "-protocol_whitelist", "pipe", "-probesize", "8388608", "-analyzeduration", "3000000",
                             "-threads", "2", "-f", "mpegts", "-i", "pipe:0", "-map", "0:v:0", "-sn", "-dn",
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
        guard isCurrent(item) else { throw VideoPreviewError.changed }
        guard let decoder = decoderURL else { throw VideoPreviewError.decoderMissing }
        let isClip: Bool
        let options: [String]
        switch output {
        case .clip:
            isClip = true
            options = ["-t", String(clipSeconds), "-vf", "scale=w='min(960,iw)':h='min(540,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1",
                       "-fps_mode", "vfr", "-c:v", "libx264", "-threads", "2", "-preset", "veryfast", "-crf", "22",
                       "-pix_fmt", "yuv420p", "-fs", "12582912", "-movflags", "+faststart", "-f", "mp4"]
        case .thumbnail(let requested):
            isClip = false
            let size = max(2, min(4096, requested))
            options = ["-an", "-frames:v", "1", "-vf", "scale=w='min(\(size),iw)':h='min(\(size),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
                       "-c:v", "mjpeg", "-threads", "1", "-q:v", "3", "-f", "image2", "-update", "1"]
        }
        let preview = try TransportPreview(clip: isClip)
        let input = preview.folder.appendingPathComponent("prefix.ts")
        defer { try? FileManager.default.removeItem(at: input) }
        try copyPrefix(of: item, to: input, limit: (isClip ? 32 : 8) * 1024 * 1024)
        let audio = isClip ? ["-map", "0:a:0?", "-c:a", "aac", "-ac", "2", "-b:a", "128k"] : []
        var converted = try await convert(with: decoder, input: input, output: preview.url, options: audio + options, timeout: .seconds(isClip ? 30 : 8))
        if !converted && isClip && isCurrent(item) {
            // A damaged audio track can still accompany decodable video.
            converted = try await convert(with: decoder, input: input, output: preview.url, options: ["-an"] + options, timeout: .seconds(30))
        }
        guard isCurrent(item) else { throw VideoPreviewError.changed }
        guard converted else { throw VideoPreviewError.unreadable }
        return preview
    }
}
