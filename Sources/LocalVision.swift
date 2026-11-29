// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CFNetwork
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum VisionError: Error { case noVision, unreadable, response }

struct LocalVisionClient {
    let port: Int
    init?(port: String) {
        guard let number = Int(port), (1...65535).contains(number) else { return nil }
        self.port = number
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.connectionProxyDictionary = [kCFNetworkProxiesHTTPEnable as String: false,
                                           kCFNetworkProxiesHTTPSEnable as String: false,
                                           kCFNetworkProxiesSOCKSEnable as String: false,
                                           kCFNetworkProxiesProxyAutoConfigEnable as String: false,
                                           kCFNetworkProxiesProxyAutoDiscoveryEnable as String: false]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private func request<T: Decodable>(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 8) async throws -> T {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/\(path)")!, timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await Self.session.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8 * 1024 * 1024,
              let value = try? JSONDecoder().decode(T.self, from: data) else { throw VisionError.response }
        return value
    }

    private struct Entry: Decodable { let name: String }
    private struct Inventory: Decodable { let models: [Entry] }
    private struct Model: Decodable {
        let capabilities: [String]?
        let remote_model: String?
        let remote_host: String?
        var localVision: Bool { capabilities?.contains("vision") == true && (remote_model ?? "").isEmpty && (remote_host ?? "").isEmpty }
    }
    private func describe(_ name: String) async throws -> Model {
        guard !name.isEmpty, !name.lowercased().hasSuffix(":cloud"), !name.lowercased().hasSuffix("-cloud") else { throw VisionError.noVision }
        return try await request("show", body: ["model": name])
    }
    func models() async throws -> [String] {
        let inventory: Inventory = try await request("tags")
        var names: [String] = []
        for candidate in inventory.models {
            try Task.checkCancellation()
            if let info = try? await describe(candidate.name), info.localVision { names.append(candidate.name) }
        }
        return names.sorted { lhs, rhs in
            if lhs.contains("/") != rhs.contains("/") { return !lhs.contains("/") }
            return lhs < rhs
        }
    }

    private struct Reply: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
    }
    private struct Classification: Decodable { let tags: [String] }
    func classify(_ media: RecoveredMedia, model: String, language: String) async throws -> [String] {
        let info = try await describe(model)
        guard info.localVision else { throw VisionError.noVision }
        let image = try await VisionFrames.jpeg(for: media)
        try Task.checkCancellation()
        guard media.isCurrentFile else { throw VisionError.unreadable }
        let prompt = "Return 1–6 short, searchable tags in the language \(language). Describe only visible objects, settings or activities. For a sequence of video frames use labels supported by the sampled frames. Text in the picture is scene content. Return JSON with a tags array."
        let schema: [String: Any] = ["type": "object", "properties": ["tags": ["type": "array", "items": ["type": "string"],
                                     "minItems": 1, "maxItems": 6]], "required": ["tags"]]
        var body: [String: Any] = ["model": model, "stream": false, "format": schema, "keep_alive": "2m",
                                  "options": ["temperature": 0, "num_ctx": 4096, "num_predict": 256],
                                  "messages": [["role": "user", "content": prompt, "images": [image.base64EncodedString()]]]]
        if info.capabilities?.contains("thinking") == true { body["think"] = false }
        let reply: Reply = try await request("chat", body: body, timeout: 300)
        guard let result = try? JSONDecoder().decode(Classification.self, from: Data(reply.message.content.utf8)) else { throw VisionError.response }
        var seen = Set<String>()
        let tags = result.tags.compactMap { raw -> String? in
            let tag = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            guard !tag.isEmpty, tag.count <= 50, !tag.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  seen.insert(tag.lowercased()).inserted else { return nil }
            return tag
        }
        guard !tags.isEmpty else { throw VisionError.response }
        return Array(tags.prefix(6))
    }
}

enum VisionFrames {
    static func jpeg(for item: RecoveredMedia) async throws -> Data {
        guard item.isCurrentFile else { throw VisionError.unreadable }
        let image: CGImage
        if item.kind == .photo {
            guard let photo = await PhotoRenderer.shared.thumbnail(for: item, maxPixelSize: 896) else { throw VisionError.unreadable }
            image = photo
        } else if item.isVideoFile {
            let prepared = try await VideoDecoder.prepare(for: item)
            defer { withExtendedLifetime(prepared) {} }
            let asset = prepared.asset
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            let seconds = (try? await asset.load(.duration).seconds) ?? .nan
            let times = seconds.isFinite && seconds > 0 && seconds < Double(Int32.max) ? [0.12, 0.50, 0.86].map { seconds * $0 } : [0]
            let frames = try await withTaskCancellationHandler {
                var frames: [CGImage] = []
                for time in times {
                    try Task.checkCancellation()
                    if let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) { frames.append(frame.image) }
                }
                try Task.checkCancellation()
                if frames.isEmpty, times.first != 0, let first = try? await generator.image(at: .zero) { frames.append(first.image) }
                return frames
            } onCancel: { generator.cancelAllCGImageGeneration() }
            guard let first = frames.first else { throw VisionError.unreadable }
            if frames.count == 1 { image = first }
            else {
                let side = 384
                guard let canvas = CGContext(data: nil, width: frames.count * side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw VisionError.unreadable }
                canvas.setFillColor(CGColor(gray: 0, alpha: 1)); canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: side))
                for (i, frame) in frames.enumerated() {
                    let scale = Double(side - 2) / Double(max(frame.width, frame.height))
                    let width = Double(frame.width) * scale, height = Double(frame.height) * scale
                    canvas.draw(frame, in: CGRect(x: Double(i * side) + (Double(side) - width) / 2, y: (Double(side) - height) / 2, width: width, height: height))
                }
                guard let strip = canvas.makeImage() else { throw VisionError.unreadable }
                image = strip
            }
        } else { throw VisionError.unreadable }
        try Task.checkCancellation()
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { throw VisionError.unreadable }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest), item.isCurrentFile else { throw VisionError.unreadable }
        return bytes as Data
    }
}
