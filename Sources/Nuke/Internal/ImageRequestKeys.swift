// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation

/// Uniquely identifies a cache processed image.
final class MemoryCacheKey: Hashable, Sendable {
    // Using a reference type turned out to be significantly faster
    private let _hashValue: Int
    /// The custom key, or the image ID of the request.
    private let key: String?
    private let processors: [ImageProcessorID]
    private let scale: Float
    private let thumbnail: ImageRequest.ThumbnailOptions?
    private let isCustomKey: Bool

    init(customKey: String) {
        self.key = customKey
        self.isCustomKey = true
        self.scale = 1
        self.thumbnail = nil
        self.processors = []

        var hasher = Hasher()
        hasher.combine(customKey)
        self._hashValue = hasher.finalize()
    }

    init(_ request: borrowing ImageRequest) {
        self.key = request.imageID
        self.isCustomKey = false
        self.scale = Float(request.scale)
        self.thumbnail = request.thumbnail
        self.processors = request.processorsIdentity

        var hasher = Hasher()
        hasher.combine(key)
        hasher.combine(scale)
        hasher.combine(thumbnail)
        hasher.combine(processors.count)
        self._hashValue = hasher.finalize()
    }

    /// The key a delegate returned from `cacheKey(for:pipeline:)`, if it did.
    var customKey: String? {
        isCustomKey ? key : nil
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(_hashValue)
    }

    static func == (lhs: MemoryCacheKey, rhs: MemoryCacheKey) -> Bool {
        lhs === rhs || (lhs._hashValue == rhs._hashValue && lhs.isCustomKey == rhs.isCustomKey && lhs.key == rhs.key && lhs.scale == rhs.scale && lhs.thumbnail == rhs.thumbnail && lhs.processors == rhs.processors)
    }
}

// MARK: - Identifying Tasks

/// Uniquely identifies a task of retrieving the processed image.
final class TaskLoadImageKey: Hashable, Sendable {
    private let loadKey: TaskFetchOriginalImageKey
    private let options: ImageRequest.Options
    private let processors: [ImageProcessorID]
    // Computed once: the pool hashes a key on lookup, on insert, and again when
    // the task is disposed.
    private let _hashValue: Int

    init(_ request: borrowing ImageRequest) {
        self.loadKey = TaskFetchOriginalImageKey(request)
        self.options = request.options
        self.processors = request.processorsIdentity

        var hasher = Hasher()
        hasher.combine(loadKey)
        hasher.combine(options)
        hasher.combine(processors.count)
        self._hashValue = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(_hashValue)
    }

    static func == (lhs: TaskLoadImageKey, rhs: TaskLoadImageKey) -> Bool {
        lhs === rhs || (lhs._hashValue == rhs._hashValue && lhs.loadKey == rhs.loadKey && lhs.options == rhs.options && lhs.processors == rhs.processors)
    }
}

/// Uniquely identifies a task of retrieving the original image.
struct TaskFetchOriginalImageKey: Hashable {
    // Declared first, so the synthesized `==` rejects on it before it compares
    // the image IDs.
    private let _hashValue: Int
    private let dataLoadKey: TaskFetchOriginalDataKey
    private let thumbnail: ImageRequest.ThumbnailOptions?
    private let scale: Float

    init(_ request: borrowing ImageRequest) {
        self.dataLoadKey = TaskFetchOriginalDataKey(request)
        self.scale = Float(request.scale)
        self.thumbnail = request.thumbnail

        var hasher = Hasher()
        hasher.combine(dataLoadKey)
        hasher.combine(scale)
        hasher.combine(thumbnail)
        self._hashValue = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(_hashValue)
    }
}

/// Uniquely identifies a task of retrieving the original image data.
struct TaskFetchOriginalDataKey: Hashable {
    // Declared first, so the synthesized `==` rejects on it before it compares
    // the image IDs.
    private let _hashValue: Int
    private let imageID: String?
    // A custom ID says that it's a different image, even with the same URL: the
    // data is stored under it, and a decoder can read it. `nil` for the default.
    private let customImageID: String?
    private let cachePolicy: URLRequest.CachePolicy
    private let flags: Flags

    init(_ request: borrowing ImageRequest) {
        self.imageID = request.originalImageID
        let customImageID = request.customImageID
        self.customImageID = customImageID == imageID ? nil : customImageID
        var flags: Flags = []
        if request.options.contains(.skipDataLoadingQueue) {
            flags.insert(.skipsDataLoadingQueue)
        }
        switch request.resource {
        case .url, .data, .image:
            self.cachePolicy = .useProtocolCachePolicy
        case let .urlRequest(urlRequest):
            self.cachePolicy = urlRequest.cachePolicy
            if !urlRequest.allowsCellularAccess {
                flags.insert(.noCellularAccess)
            }
            if !urlRequest.allowsConstrainedNetworkAccess {
                flags.insert(.noConstrainedNetworkAccess)
            }
            if !urlRequest.allowsExpensiveNetworkAccess {
                flags.insert(.noExpensiveNetworkAccess)
            }
        }
        self.flags = flags

        var hasher = Hasher()
        hasher.combine(imageID)
        hasher.combine(self.customImageID)
        hasher.combine(cachePolicy)
        hasher.combine(flags)
        self._hashValue = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(_hashValue)
    }

    /// The rest of what decides whether a request can join a fetch, in one
    /// byte. Each is set when a request departs from the default, so most
    /// requests have none.
    private struct Flags: OptionSet, Hashable {
        let rawValue: UInt8

        // The system fails a request kept off a network, in Low Data Mode or
        // on an expensive or a cellular one, so it must not join a fetch that
        // is allowed on it, or the other way around.
        static let noCellularAccess = Flags(rawValue: 1 << 0)
        static let noConstrainedNetworkAccess = Flags(rawValue: 1 << 1)
        static let noExpensiveNetworkAccess = Flags(rawValue: 1 << 2)
        // A request that skips the queue must not join a fetch waiting in it.
        static let skipsDataLoadingQueue = Flags(rawValue: 1 << 3)
    }
}
