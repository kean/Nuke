// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation

/// Resumable data support. For more info see:
/// - https://developer.apple.com/library/content/qa/qa1761/_index.html
struct ResumableData: Sendable {
    let data: Data
    let validator: String // Either Last-Modified or ETag

    /// - parameter resumedDataCount: The number of bytes `data` already had
    /// before `response` – the "Content-Length" of a "206 Partial Content"
    /// response covers only the remaining bytes.
    init?(response: URLResponse, data: Data, resumedDataCount: Int64 = 0) {
        // Check if "Accept-Ranges" is present and the response is valid.
        guard !data.isEmpty,
            let response = response as? HTTPURLResponse,
            Int64(data.count) - resumedDataCount < response.expectedContentLength,
            response.statusCode == 200 /* OK */ || response.statusCode == 206, /* Partial Content */
            let acceptRanges = response.allHeaderFields["Accept-Ranges"] as? String,
            acceptRanges.lowercased() == "bytes",
            let validator = ResumableData._validator(from: response) else {
                return nil
        }

        // NOTE: https://developer.apple.com/documentation/foundation/httpurlresponse/1417930-allheaderfields
        // HTTP headers are case insensitive. To simplify your code, certain
        // header field names are canonicalized into their standard form.
        // For example, if the server sends a content-length header,
        // it is automatically adjusted to be Content-Length.

        self.data = data; self.validator = validator
    }

    private static func _validator(from response: HTTPURLResponse) -> String? {
        if let entityTag = response.allHeaderFields["ETag"] as? String {
            return entityTag // Prefer ETag
        }
        // There seems to be a bug with ETag where HTTPURLResponse would canonicalize
        // it to Etag instead of ETag
        // https://bugs.swift.org/browse/SR-2429
        if let entityTag = response.allHeaderFields["Etag"] as? String {
            return entityTag // Prefer ETag
        }
        if let lastModified = response.allHeaderFields["Last-Modified"] as? String {
            return lastModified
        }
        return nil
    }

    func resume(request: inout URLRequest) {
        var headers = request.allHTTPHeaderFields ?? [:]
        // "bytes=1000-" means bytes from 1000 up to the end (inclusive)
        headers["Range"] = "bytes=\(data.count)-"
        headers["If-Range"] = validator
        request.allHTTPHeaderFields = headers
    }

    // Check if the server decided to resume the response.
    static func isResumedResponse(_ response: URLResponse) -> Bool {
        // "206 Partial Content" (server accepted "If-Range")
        (response as? HTTPURLResponse)?.statusCode == 206
    }

    /// Where the body of a "206 Partial Content" response to the resumed
    /// request starts in the resource: at the end of the saved bytes, or at
    /// zero if the server sent all of it. `nil` if it's anything other than
    /// the rest of the resource, which a server is free to send: some cap an
    /// open-ended range.
    func offset(of response: URLResponse) -> Int64? {
        guard let range = ContentRange(response),
              range.total.map({ range.end == $0 - 1 }) ?? true else {
            return nil
        }
        return range.start == 0 || range.start == Int64(data.count) ? range.start : nil
    }
}

/// The "Content-Range" of a "206 Partial Content" response:
/// "bytes 1000-1999/2000", or "bytes 1000-1999/*" if the size is unknown.
struct ContentRange: Equatable {
    let start: Int64
    /// Inclusive.
    let end: Int64
    let total: Int64?
}

extension ContentRange {
    init?(_ response: URLResponse) {
        guard let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") else {
            return nil
        }
        self.init(value)
    }

    init?(_ value: String) {
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else {
            return nil
        }
        let rangeAndTotal = parts[1].split(separator: "/")
        guard rangeAndTotal.count == 2 else {
            return nil
        }
        let bounds = rangeAndTotal[0].split(separator: "-")
        guard bounds.count == 2,
              let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start <= end else {
            return nil
        }
        if rangeAndTotal[1] == "*" {
            self.total = nil
        } else {
            guard let total = Int64(rangeAndTotal[1]), end < total else {
                return nil
            }
            self.total = total
        }
        self.start = start
        self.end = end
    }
}

/// Shared cache, uses the same memory pool across multiple pipelines.
@ImagePipelineActor
final class ResumableDataStorage {
    static let shared = ResumableDataStorage()

    private var registeredPipelines = Set<UUID>()

    private var cache: Cache<Key, ResumableData>?

    // MARK: Registration

    /// Cost limit for resumable data: 1% of physical memory, capped at 32 MB.
    static var defaultCostLimit: Int {
        min(Int(Double(ProcessInfo.processInfo.physicalMemory) * 0.01), 32 * 1024 * 1024)
    }

    func register(_ id: UUID) {
        if registeredPipelines.isEmpty {
            cache = Cache(costLimit: ResumableDataStorage.defaultCostLimit, countLimit: 100)
        }
        registeredPipelines.insert(id)
    }

    func unregister(_ id: UUID) {
        registeredPipelines.remove(id)
        if registeredPipelines.isEmpty {
            cache = nil // Deallocate storage
        }
    }

    func removeAllResponses() {
        cache?.removeAllCachedValues()
    }

    // MARK: Storage

    func removeResumableData(for request: ImageRequest, pipeline: ImagePipeline) -> ResumableData? {
        guard let key = Key(request: request, pipeline: pipeline) else { return nil }
        return cache?.removeValue(forKey: key)
    }

    func storeResumableData(_ data: ResumableData, for request: ImageRequest, pipeline: ImagePipeline) {
        guard let key = Key(request: request, pipeline: pipeline) else { return }
        cache?.set(data, forKey: key, cost: data.data.count)
    }

    private struct Key: Hashable {
        let pipelineId: UUID
        let imageId: String

        init?(request: ImageRequest, pipeline: ImagePipeline) {
            guard let imageId = request.imageID else {
                return nil
            }
            self.pipelineId = pipeline.id
            self.imageId = imageId
        }
    }
}
