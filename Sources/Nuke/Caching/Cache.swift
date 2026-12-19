// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit.UIApplication
#endif

// Internal memory-cache implementation.
final class Cache<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    // Can't use `NSCache`: it treats the cost limit as a hint, and doesn't say
    // what it evicts

    struct Configuration {
        var costLimit: Int { didSet { recomputeEntryMaxCost() } }
        var countLimit: Int
        var ttl: TimeInterval?
        var entryCostLimit: Double { didSet { recomputeEntryMaxCost() } }
        private(set) var entryMaxCost: Int = .max

        init(costLimit: Int, countLimit: Int, ttl: TimeInterval?, entryCostLimit: Double) {
            self.costLimit = costLimit
            self.countLimit = countLimit
            self.ttl = ttl
            self.entryCostLimit = entryCostLimit
            recomputeEntryMaxCost()
        }

        private mutating func recomputeEntryMaxCost() {
            let clamped = max(0, min(entryCostLimit, 1))
            let product = clamped * Double(costLimit)
            entryMaxCost = product >= Double(Int.max) ? .max : Int(product)
        }
    }

    var conf: Configuration {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _conf
        }
        set {
            lock.lock()
            defer { unlock() }
            _conf = newValue
        }
    }

    @exclusivity(unchecked) private var _conf: Configuration {
        didSet { _trim() }
    }

    var totalCost: Int {
        lock.lock()
        defer { lock.unlock() }
        return _totalCost
    }

    var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }

    // These and `_conf` are only accessed under `lock`, so the runtime
    // exclusivity checks can't catch anything, and they cost a
    // `swift_beginAccess` on every lookup. Moving the state into the lock's
    // storage would drop them too, but put `map` on the cache line that
    // contending threads write the lock word to.
    @exclusivity(unchecked) private var _totalCost = 0
    @exclusivity(unchecked) private var map = [Key: LinkedList<Entry>.Node]()
    // The entries removed while the lock is held, which `unlock()` releases
    // after unlocking: freeing a decoded image takes up to milliseconds, and
    // every reader would wait for it.
    @exclusivity(unchecked) private var _removed: LinkedList<Entry>.Node?
    private let list = LinkedList<Entry>()
    private let lock = OSAllocatedUnfairLock()
    private let memoryPressure: DispatchSourceMemoryPressure
    private var notificationObserver: AnyObject?

    init(costLimit: Int, countLimit: Int) {
        self._conf = Configuration(costLimit: costLimit, countLimit: countLimit, ttl: nil, entryCostLimit: 0.1)

        // Not on the main queue: freeing the images of a full cache takes
        // 10-20 ms on an iOS simulator.
        self.memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        self.memoryPressure.setEventHandler { [weak self] in
            self?.removeAllCachedValues()
        }
        self.memoryPressure.activate()

#if os(iOS) || os(tvOS) || os(visionOS)
        Task {
            await registerForEnterBackground()
        }
#endif
    }

    deinit {
        memoryPressure.cancel()
    }

#if os(iOS) || os(tvOS) || os(visionOS)
    @MainActor private func registerForEnterBackground() {
        notificationObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.clearCacheOnEnterBackground()
        }
    }
#endif

    func value(forKey key: Key) -> Value? {
        lock.lock()

        guard let node = map[key] else {
            lock.unlock()
            return nil
        }

        guard !node.value.isExpired else {
            _remove(node: node)
            unlock()
            return nil
        }

        // CLOCK / second-chance: mark as referenced instead of touching the
        // linked list. Shrinks the read critical section to a single store
        // so the unfair lock is held for less time under contention.
        if !node.value.referenced {
            node.value.referenced = true
        }

        let value = node.value.value
        lock.unlock()
        return value
    }

    func set(_ value: Value, forKey key: Key, cost: Int = 0, ttl: TimeInterval? = nil) {
        lock.lock()

        guard cost < _conf.entryMaxCost else {
            // The value replaces the one stored for the key even if it can't be cached.
            if let node = map[key] {
                _remove(node: node)
            }
            unlock()
            return
        }

        let ttl = ttl ?? _conf.ttl
        let expirationTimestamp = ttl.map { Date.timeIntervalSinceReferenceDate + $0 } ?? 0
        var entry = Entry(value: value, key: key, cost: cost, expirationTimestamp: expirationTimestamp)
        let node = _add(&entry)
        if _totalCost > _conf.costLimit || map.count > _conf.countLimit {
            _trim(sparing: node)
        }
        unlock()
        withExtendedLifetime(entry) {} // The entry it replaced, if any
    }

    @discardableResult
    func removeValue(forKey key: Key) -> Value? {
        lock.lock()
        defer { unlock() }

        guard let node = map[key] else {
            return nil
        }
        _remove(node: node)
        return node.value.value
    }

    /// Adds the entry, or swaps it with the one stored for its key, which the
    /// caller then holds and releases after unlocking.
    private func _add(_ element: inout Entry) -> LinkedList<Entry>.Node {
        let node: LinkedList<Entry>.Node
        if let existingNode = map[element.key] {
            // Reuse the node to avoid a heap allocation on overwrite.
            _totalCost += element.cost - existingNode.value.cost
            swap(&existingNode.value, &element)
            // An update counts as a use; let CLOCK protect it on the next sweep.
            existingNode.value.referenced = true
            node = existingNode
        } else {
            node = list.append(element)
            map[element.key] = node
            _totalCost += element.cost
        }
        return node
    }

    private func _remove(node: LinkedList<Entry>.Node) {
        list.remove(node)
        map[node.value.key] = nil
        _totalCost -= node.value.cost
        node.link(to: _removed)
        _removed = node
    }

    /// Unlocks, and then releases the entries removed while the lock was held.
    private func unlock() {
        guard let removed = _removed else {
            return lock.unlock()
        }
        _removed = nil
        lock.unlock()
        removed.unlinkFollowing()
    }

    func removeAllCachedValues() {
        lock.lock()
        // Takes the storage out, and releases the entries after unlocking.
        var removedMap = map
        map = [:]
        let first = list.removeAllNodes()
        _totalCost = 0
        lock.unlock()
        // The nodes keep each other, so the walk frees them, in list order,
        // which was 20% faster than the dictionary's order.
        removedMap.removeAll()
        first?.unlinkFollowing()
    }

    private func clearCacheOnEnterBackground() {
        // Remove most of the stored items when entering background.
        // This behavior is similar to `NSCache` (which removes all
        // items). This feature is not documented and may be subject
        // to change in future versions.
        lock.lock()
        defer { unlock() }

        _trim(toCost: Int(Double(_conf.costLimit) * 0.1))
        _trim(toCount: Int(Double(_conf.countLimit) * 0.1))
    }

    private func _trim() {
        if _totalCost <= _conf.costLimit && map.count <= _conf.countLimit {
            return
        }
        _trim(toCost: _conf.costLimit)
        _trim(toCount: _conf.countLimit)
    }

    /// Trims the cache without evicting `node`, the entry just stored, unless
    /// it alone exceeds a limit.
    private func _trim(sparing node: LinkedList<Entry>.Node) {
        // The sweep moves every referenced entry behind the entry just stored,
        // so once all of them were read, it would reach that entry first and
        // evict it. Shield it for this sweep, from the tail, so the victim is
        // one of the other entries, as in CLOCK, then put it back behind the
        // entries the sweep moved.
        let isReferenced = node.value.referenced
        node.value.referenced = true
        list.moveToLast(node)
        _trim(toCost: _conf.costLimit)
        _trim(toCount: _conf.countLimit)
        if !isReferenced { // A new entry stays unreferenced until it's read
            node.value.referenced = false
        }
        if !list.isEmpty { // Otherwise, a limit of 0 evicted it too
            list.moveToLast(node)
        }
    }

    func trim(toCost limit: Int) {
        lock.lock()
        defer { unlock() }
        _trim(toCost: limit)
    }

    private func _trim(toCost limit: Int) {
        _trim(while: { _totalCost > limit })
    }

    func trim(toCount limit: Int) {
        lock.lock()
        defer { unlock() }
        _trim(toCount: limit)
    }

    private func _trim(toCount limit: Int) {
        _trim(while: { map.count > limit })
    }

    private func _trim(while condition: () -> Bool) {
        // CLOCK sweep: a referenced entry gets its bit cleared and moved to
        // the back (second chance); an unreferenced entry is evicted. Each
        // entry can survive at most one full pass before becoming a candidate.
        while condition(), let node = list.first {
            if node.value.referenced {
                node.value.referenced = false
                list.moveToLast(node)
            } else {
                _remove(node: node)
            }
        }
    }

    private struct Entry {
        let value: Value
        let key: Key
        let cost: Int
        // 0 means "never expires" — saves 8 bytes vs. `Date?` and avoids
        // the optional unwrap on every lookup.
        let expirationTimestamp: TimeInterval
        // CLOCK reference bit: set on read/update, cleared by the eviction sweep.
        var referenced: Bool = false
        var isExpired: Bool {
            expirationTimestamp != 0 && expirationTimestamp < Date.timeIntervalSinceReferenceDate
        }
    }
}
