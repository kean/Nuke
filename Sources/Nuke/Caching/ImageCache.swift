// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
#if !os(macOS)
import UIKit
#else
import Cocoa
#endif

/// A memory cache that evicts with the CLOCK algorithm, an approximation of
/// LRU.
///
/// The elements stored in cache are automatically discarded if either *cost* or
/// *count* limit is reached. An element that was read since the last sweep gets
/// a second chance; the ones that weren't are evicted first, oldest first. A
/// read only sets a flag, so it is cheap under contention, but the cache doesn't
/// keep the elements in the exact order they were last used.
///
/// The default cost limit represents a number of bytes and is calculated based
/// on the amount of physical memory available on the device. The default count
/// limit is set to `Int.max`.
///
/// ``ImageCache`` automatically removes all stored elements when it receives a
/// memory warning. On iOS, tvOS, and visionOS, it also automatically removes
/// *most* stored elements when the app enters the background.
public final class ImageCache: ImageCaching {
    private let impl: Cache<ImageCacheKey, ImageContainer>

    /// The maximum total cost that the cache can hold.
    public var costLimit: Int {
        get { impl.conf.costLimit }
        set { impl.conf.costLimit = newValue }
    }

    /// The maximum number of items that the cache can hold.
    public var countLimit: Int {
        get { impl.conf.countLimit }
        set { impl.conf.countLimit = newValue }
    }

    /// Default TTL (time to live) for each entry. Can be used to make sure that
    /// the entries get validated at some point. `nil` (never expire) by default.
    public var ttl: TimeInterval? {
        get { impl.conf.ttl }
        set { impl.conf.ttl = newValue }
    }

    /// The maximum cost of an entry in proportion to the ``costLimit``.
    /// By default, `0.1`.
    public var entryCostLimit: Double {
        get { impl.conf.entryCostLimit }
        set { impl.conf.entryCostLimit = newValue }
    }

    /// The total number of items in the cache.
    public var totalCount: Int { impl.totalCount }

    /// The total cost of items in the cache.
    public var totalCost: Int { impl.totalCost }

    /// The shared ``ImageCache`` instance.
    public static let shared = ImageCache()

    /// Initializes an ``ImageCache`` instance.
    /// - parameter costLimit: The cost limit in bytes. Defaults to a value
    /// calculated based on the amount of physical memory available on the device.
    /// - parameter countLimit: `Int.max` by default.
    public init(costLimit: Int = ImageCache.defaultCostLimit, countLimit: Int = Int.max) {
        impl = Cache(costLimit: costLimit, countLimit: countLimit)
    }

    /// Returns a cost limit computed based on the amount of the physical memory
    /// available on the device: three quarters of the one budget decoded images
    /// get – 15% of the physical memory – capped at 768 MB. The cache uses a
    /// custom CLOCK eviction policy that enforces this limit precisely, unlike
    /// `NSCache` which treats cost limits as hints.
    public static var defaultCostLimit: Int {
        min(defaultMemoryBudget / 4 * 3, 805_306_368) // 768 MB
    }

    /// The memory decoded images may occupy overall, in bytes: 20% of the
    /// device's physical memory.
    ///
    /// One figure, split two ways: ``defaultCostLimit`` takes three quarters
    /// of it for the images this cache holds, and `AnimatedImageFramePool` in
    /// NukeUI takes the rest for the decoded frames of the animations being
    /// played – so playing animations doesn't raise what an app's images may
    /// cost in memory, and an app tuning that cost has one figure to move.
    package static var defaultMemoryBudget: Int {
        Int(Double(ProcessInfo.processInfo.physicalMemory) * 0.20)
    }

    public subscript(key: ImageCacheKey) -> ImageContainer? {
        get { impl.value(forKey: key) }
        set {
            if let image = newValue {
                impl.set(image, forKey: key, cost: cost(for: image))
            } else {
                impl.removeValue(forKey: key)
            }
        }
    }

    /// Removes all cached images.
    public func removeAll() {
        impl.removeAllCachedValues()
    }

    /// Removes the items that weren't read recently from the cache until the
    /// total cost of the remaining items is less than the given cost limit.
    public func trim(toCost limit: Int) {
        impl.trim(toCost: limit)
    }

    /// Removes the items that weren't read recently from the cache until the
    /// total count of the remaining items is less than the given count limit.
    public func trim(toCount limit: Int) {
        impl.trim(toCount: limit)
    }

    /// Returns cost for the given image by approximating its bitmap size in bytes in memory.
    func cost(for container: ImageContainer) -> Int {
        container.memoryCost
    }
}

extension ImageContainer {
    /// An approximation of what the image costs in memory, in bytes, and what
    /// ``ImageCache`` charges it against its cost limit.
    var memoryCost: Int {
        memoryCost(of: image.cgImage)
    }

    /// - parameter cgImage: The bitmap of ``image``, for a caller that has
    /// already read it.
    func memoryCost(of cgImage: CGImage?) -> Int {
        // `ImageContainer/animation` shares this buffer, so it is counted once.
        // So does a video asset in `userInfo`, which a processor keeps when it
        // drops `data`: the larger of the two is what the container holds.
        let dataCost = max(data?.count ?? 0, retainedDataCost)

        // bytesPerRow * height gives a rough estimation of how much memory
        // image uses in bytes. In practice this algorithm combined with a
        // conservative default cost limit works OK.
        guard let cgImage else {
            return 1 + dataCost
        }
        return cgImage.bytesPerRow * cgImage.height + dataCost
    }

    private var retainedDataCost: Int {
        var cost = 0
        for value in userInfo.values {
            if let value = value as? any ImageDataRetaining {
                cost = max(cost, value.retainedByteCount)
            }
        }
        return cost
    }
}

/// A ``ImageContainer/userInfo`` value that keeps the image data in memory,
/// such as the asset `NukeVideo` plays a video from, so that ``ImageCache``
/// charges for the data after a processor drops ``ImageContainer/data``.
package protocol ImageDataRetaining {
    /// The bytes of the image data the value keeps alive.
    var retainedByteCount: Int { get }
}
