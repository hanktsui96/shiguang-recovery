// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

extension RecoveryCandidate {
    var canOpenPreview: Bool { canPreview || kind == .video }
}

// Catalog ranges describe a virtual file. The handle stays alive for the video
// player's asynchronous reads and is always opened read-only.
struct CandidateBytes: @unchecked Sendable {
    let item: RecoveryCandidate
    private let handle: FileHandle
    private let reader: CatalogReader

    init(item: RecoveryCandidate, config: RecoveryConfig, disk: RecoveryDisk?, authorize: Bool) throws {
        guard config.isCatalog, item.isValid(for: config), item.canOpenPreview else { throw VideoPreviewError.unreadable }
        self.item = item
        if config.source.isDevice {
            guard let disk, config.source.matches(RecoverySource(disk: disk)) else { throw RecoveryError(DiskAttachment.changed) }
            let attachment = try DiskAttachment(disk)
            handle = try DiskAccessSessions.shared.previewHandle(for: attachment, authorize: authorize)
            reader = CatalogReader(descriptor: handle.fileDescriptor, sourceSize: disk.size, sectorSize: Int64(disk.blockSize))
        } else {
            let image = try config.source.checkedImageURL()
            let fd = open(image.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw VideoPreviewError.changed }
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var opened = stat(), current = stat()
            guard fstat(fd, &opened) == 0, lstat(image.path, &current) == 0,
                  opened.st_dev == current.st_dev, opened.st_ino == current.st_ino,
                  opened.st_size == config.source.size, opened.st_mode & S_IFMT == S_IFREG else { throw VideoPreviewError.changed }
            reader = CatalogReader(descriptor: fd, sourceSize: config.source.size, sectorSize: 1)
        }
        try reader.verifySample(item)
    }

    func read(from offset: Int64, count: Int) throws -> Data {
        try withExtendedLifetime(handle) { try reader.read(item, offset: offset, count: count) }
    }
}

final class CandidateVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    private let bytes: CandidateBytes
    private let queue = DispatchQueue(label: "tw.local.shiguang.candidate-video", qos: .utility)
    private var remaining: Int64?

    init(bytes: CandidateBytes, limit: Int64? = nil) {
        self.bytes = bytes
        remaining = limit
        let url = URL(string: "shiguang-candidate://media/" + bytes.item.name)!
        asset = AVURLAsset(url: url)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentLength = bytes.item.size
            info.contentType = UTType(filenameExtension: bytes.item.fileExtension)?.identifier ?? UTType.movie.identifier
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { request.finishLoading(); return true }
        guard data.requestedOffset >= 0, data.requestedOffset <= bytes.item.size else {
            request.finishLoading(with: VideoPreviewError.unreadable)
            return true
        }
        let amount = data.requestsAllDataToEndOfResource ? bytes.item.size - data.requestedOffset : Int64(data.requestedLength)
        let end = data.requestedOffset + min(bytes.item.size - data.requestedOffset, max(0, amount))
        respond(to: request, data: data, end: end)
        return true
    }

    private func respond(to request: AVAssetResourceLoadingRequest, data: AVAssetResourceLoadingDataRequest, end: Int64) {
        guard !request.isCancelled else { return }
        let offset = max(data.currentOffset, data.requestedOffset)
        guard offset < end else { request.finishLoading(); return }
        let count = Int(min(256 * 1024, end - offset))
        do {
            if let remaining {
                guard count <= remaining else { throw VideoPreviewError.unreadable }
                self.remaining = remaining - Int64(count)
            }
            data.respond(with: try bytes.read(from: offset, count: count))
            if offset + Int64(count) == end { request.finishLoading(); return }
            queue.async { [self] in respond(to: request, data: data, end: end) }
        } catch { request.finishLoading(with: error) }
    }
}

enum CandidateContent {
    case photo(NSImage)
    case video(CandidateVideoLoader)
}

actor CandidatePreviewAccess {
    static let shared = CandidatePreviewAccess()
    private let thumbs = NSCache<NSString, NSImage>()
    private let thumbnailJobs = AsyncWorkLimiter(limit: 1)

    init() { thumbs.countLimit = 250; thumbs.totalCostLimit = 32 * 1024 * 1024 }

    func thumbnail(_ item: RecoveryCandidate, config: RecoveryConfig, disk: RecoveryDisk?) async -> NSImage? {
        let key = "\(config.id)/\(item.id):\(item.sample)" as NSString
        if let image = thumbs.object(forKey: key) { return image }
        guard await thumbnailJobs.acquire() else { return nil }
        let result: NSImage?
        if let cached = thumbs.object(forKey: key) { result = cached }
        else if let bytes = try? open(item, config: config, disk: disk, authorize: false) {
            if item.kind == .photo { result = try? image(bytes, pixels: 256, limit: 8 * 1024 * 1024) }
            else {
                let video = CandidateVideoLoader(bytes: bytes, limit: 8 * 1024 * 1024)
                let frame = try? await Self.videoFrame(video, pixels: 256)
                result = frame.map { NSImage(cgImage: $0, size: .zero) }
            }
            if let result, !Task.isCancelled { thumbs.setObject(result, forKey: key, cost: 256 * 256 * 4) }
        } else { result = nil }
        await thumbnailJobs.release()
        return Task.isCancelled ? nil : result
    }

    func preview(_ item: RecoveryCandidate, config: RecoveryConfig, disk: RecoveryDisk?) async throws -> CandidateContent {
        let bytes = try open(item, config: config, disk: disk, authorize: true)
        if item.kind == .photo { return .photo(try image(bytes, pixels: 2048, limit: item.size)) }
        let video = CandidateVideoLoader(bytes: bytes)
        _ = try await Self.videoFrame(video, pixels: 32)
        return .video(video)
    }

    private func open(_ item: RecoveryCandidate, config: RecoveryConfig, disk: RecoveryDisk?, authorize: Bool) throws -> CandidateBytes {
        try Task.checkCancellation()
        return try CandidateBytes(item: item, config: config, disk: disk, authorize: authorize)
    }

    private func image(_ bytes: CandidateBytes, pixels: Int, limit: Int64) throws -> NSImage {
        var data = Data()
        let count = min(limit, bytes.item.size)
        data.reserveCapacity(Int(count))
        while Int64(data.count) < count {
            try Task.checkCancellation()
            let offset = Int64(data.count)
            data.append(try bytes.read(from: offset, count: Int(min(512 * 1024, count - offset))))
        }
        func decode(type: String? = nil) -> CGImage? {
            let hint = type.map { [kCGImageSourceTypeIdentifierHint: $0] as CFDictionary }
            guard let source = CGImageSourceCreateWithData(data as CFData, hint) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ] as CFDictionary)
        }
        let frame = decode() ?? (["sr2", "arw"].contains(bytes.item.fileExtension) ? decode(type: "com.sony.arw-raw-image") : nil)
        guard let frame else { throw VideoPreviewError.unreadable }
        return NSImage(cgImage: frame, size: .zero)
    }

    private static func videoFrame(_ source: CandidateVideoLoader, pixels: Int) async throws -> CGImage {
        try await withThrowingTaskGroup(of: CGImage.self) { tasks in
            tasks.addTask { try await VideoDecoder.frame(of: source.asset, maxPixelSize: pixels) }
            tasks.addTask {
                try await Task.sleep(for: .seconds(5))
                throw VideoPreviewError.timedOut
            }
            defer { tasks.cancelAll() }
            guard let frame = try await tasks.next() else { throw VideoPreviewError.unreadable }
            return frame
        }
    }
}
