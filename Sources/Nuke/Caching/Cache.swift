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
            defer { lock.unlock() }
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
    // The list owns the nodes and the map holds them unretained, so that a
    // hit reads its node without a retain and a release.
    @exclusivity(unchecked) private var map = [Key: Unmanaged<LinkedList<Entry>.Node>]()
    private let list = LinkedList<Entry>()
    private let lock = OSAllocatedUnfairLock()
    private let memoryPressure: DispatchSourceMemoryPressure
    private var notificationObserver: AnyObject?

    init(costLimit: Int, countLimit: Int) {
        self._conf = Configuration(costLimit: costLimit, countLimit: countLimit, ttl: nil, entryCostLimit: 0.1)

        self.memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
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
        defer { lock.unlock() }

        guard let ref = map[key] else {
            return nil
        }

        // The node is borrowed: the list keeps it alive while the lock is held.
        // Removing it takes a strong reference first.
        guard !ref._withUnsafeGuaranteedRef({ $0.value.isExpired }) else {
            _remove(node: ref.takeUnretainedValue())
            return nil
        }

        // CLOCK / second-chance: mark as referenced instead of touching the
        // linked list. Shrinks the read critical section to a single store
        // so the unfair lock is held for less time under contention.
        return ref._withUnsafeGuaranteedRef { node in
            if !node.value.referenced {
                node.value.referenced = true
            }
            return node.value.value
        }
    }

    func set(_ value: Value, forKey key: Key, cost: Int = 0, ttl: TimeInterval? = nil) {
        lock.lock()
        defer { lock.unlock() }

        guard cost < _conf.entryMaxCost else {
            // The value replaces the one stored for the key even if it can't be cached.
            if let ref = map[key] {
                _remove(node: ref.takeUnretainedValue())
            }
            return
        }

        let ttl = ttl ?? _conf.ttl
        let expirationTimestamp = ttl.map { Date.timeIntervalSinceReferenceDate + $0 } ?? 0
        let entry = Entry(value: value, key: key, cost: cost, expirationTimestamp: expirationTimestamp)
        let node = _add(entry)
        if _totalCost > _conf.costLimit || map.count > _conf.countLimit {
            _trim(sparing: node)
        }
    }

    @discardableResult
    func removeValue(forKey key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }

        guard let ref = map[key] else {
            return nil
        }
        let node = ref.takeUnretainedValue()
        _remove(node: node)
        return node.value.value
    }

    private func _add(_ element: Entry) -> LinkedList<Entry>.Node {
        let node: LinkedList<Entry>.Node
        if let existingNode = map[element.key]?.takeUnretainedValue() {
            // Reuse the node to avoid a heap allocation on overwrite.
            _totalCost -= existingNode.value.cost
            existingNode.value = element
            // An update counts as a use; let CLOCK protect it on the next sweep.
            existingNode.value.referenced = true
            node = existingNode
        } else {
            node = list.append(element)
            map[element.key] = Unmanaged.passUnretained(node)
        }
        _totalCost += element.cost
        return node
    }

    /// - important: The caller must hold a strong reference to `node`: the
    /// list held the last one.
    private func _remove(node: LinkedList<Entry>.Node) {
        map[node.value.key] = nil
        list.remove(node)
        _totalCost -= node.value.cost
    }

    func removeAllCachedValues() {
        lock.lock()
        defer { lock.unlock() }

        map.removeAll()
        list.removeAllElements()
        _totalCost = 0
    }

    private func clearCacheOnEnterBackground() {
        // Remove most of the stored items when entering background.
        // This behavior is similar to `NSCache` (which removes all
        // items). This feature is not documented and may be subject
        // to change in future versions.
        lock.lock()
        defer { lock.unlock() }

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
        defer { lock.unlock() }
        _trim(toCost: limit)
    }

    private func _trim(toCost limit: Int) {
        _trim(while: { _totalCost > limit })
    }

    func trim(toCount limit: Int) {
        lock.lock()
        defer { lock.unlock() }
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
        // 0 means "never expires" — saves 8 bytes vs. `Date?` and avoids
        // the optional unwrap on every lookup.
        let expirationTimestamp: TimeInterval
        // The cost, a count of bytes, with the CLOCK reference bit in its top
        // bit. A `Bool` of its own made the entry 33 bytes, and the list node
        // that holds it an 80-byte allocation instead of a 64-byte one.
        private var costAndReference: UInt

        init(value: Value, key: Key, cost: Int, expirationTimestamp: TimeInterval) {
            self.value = value
            self.key = key
            self.expirationTimestamp = expirationTimestamp
            self.costAndReference = UInt(cost)
        }

        var cost: Int { Int(bitPattern: costAndReference & ~Entry.referenceBit) }

        // CLOCK reference bit: set on read/update, cleared by the eviction sweep.
        var referenced: Bool {
            get { costAndReference & Entry.referenceBit != 0 }
            set {
                if newValue {
                    costAndReference |= Entry.referenceBit
                } else {
                    costAndReference &= ~Entry.referenceBit
                }
            }
        }

        private static var referenceBit: UInt { 1 << (UInt.bitWidth - 1) }
        var isExpired: Bool {
            expirationTimestamp != 0 && expirationTimestamp < Date.timeIntervalSinceReferenceDate
        }
    }
}
