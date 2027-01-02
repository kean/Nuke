// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
import Security
@testable import Nuke

private let blob = "123".data(using: .utf8)
private let otherBlob = "456".data(using: .utf8)
private let trafficKeyCount = 10

@Suite(.timeLimit(.minutes(5)))
final class DataCacheTests {
    private let cache: DataCache

    init() throws {
        cache = try DataCache(
            path: makeUniqueDirectoryURL(),
            filenameGenerator: { String($0.reversed()) }
        )
    }

    deinit {
        // The I/O has to be stopped first: a test that leaves changes staged
        // ends with a drain scheduled after the flush interval, and it would
        // re-create the directory to write them after it is removed here.
        cache.suspendIO()
        try? FileManager.default.removeItem(at: cache.path)
    }

    // MARK: Init

    @Test func initWithPath() throws {
        // Given
        let path = makeUniqueDirectoryURL()

        // When
        let cache = try DataCache(path: path, filenameGenerator: { $0 })
        defer { try? FileManager.default.removeItem(at: cache.path) }

        // Then
        #expect(cache.path == path)
        #expect(FileManager.default.fileExists(atPath: path.path))
    }

    // MARK: Default Key Encoder

    @Test func defaultKeyEncoder() throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }
        let filename = cache.filename(for: "http://test.com")
        #expect(filename == "50334ee0b51600df6397ce93ceed4728c37fee4e")
    }

    @Test func sha1() {
        #expect("http://test.com".sha1 == "50334ee0b51600df6397ce93ceed4728c37fee4e")
    }

    /// The names of the files that are already on disk: a change to the
    /// default generator orphans every one of them.
    @Test func defaultFilenames() {
        #expect(DataCache.filename(for: "") == nil)
        #expect(DataCache.filename(for: "http://test.com/example.jpeg") == "d6508d77a18185fe66de6d86114ab5ec047601f1")
        // Longer than a single SHA-1 block
        #expect(DataCache.filename(for: "http://test.com/example.jpegcom.github.kean/nuke/resize?s=(320.0, 9999.0),cm=.aspectFit,crop=false,upscale=false") == "2b9ba15e11fdeb66d16c9a567ec76daffede4d19")
        #expect(DataCache.filename(for: "ключ-🙂-キー") == "3501d5a013096b5cddfd72bae019d21233fc221b")
        // Strings bridged from Objective-C, which aren't stored as native UTF-8
        #expect(DataCache.filename(for: NSString(string: "http://test.com/example.jpeg") as String) == "d6508d77a18185fe66de6d86114ab5ec047601f1")
        #expect(DataCache.filename(for: NSString(string: "ключ-🙂-キー") as String) == "3501d5a013096b5cddfd72bae019d21233fc221b")
        // Lone surrogates are hashed as U+FFFD
        let units: [unichar] = [0x61, 0xD83D, 0x62, 0xDC00]
        #expect(DataCache.filename(for: NSString(characters: units, length: units.count) as String) == "100bcf494247472b60afe6f0d383d037b522cd76")
        #expect(DataCache.filename(for: "a\u{FFFD}b\u{FFFD}") == "100bcf494247472b60afe6f0d383d037b522cd76")
    }

    // MARK: Add

    @Test func add() {
        cache.withSuspendedIO {
            // When
            cache["key"] = blob

            // Then
            #expect(cache["key"] == blob)
        }
    }

    @Test func whenAddContentNotFlushedImmediately() {
        cache.withSuspendedIO {
            // When
            cache["key"] = blob

            // Then
            #expect(cache.contents.count == 0)
        }
    }

    @Test func addAndFlush() async {
        // Given
        cache.withSuspendedIO {
            cache["key"] = blob
        }

        // When
        await cache.flush()

        // Then
        #expect(cache.contents.count == 1)
        #expect(cache["key"] == blob)
        #expect((try? Data(contentsOf: cache.contents.first!)) == blob)
    }

    @Test func replace() {
        cache.withSuspendedIO {
            // Given
            cache["key"] = blob

            // When
            cache["key"] = otherBlob

            // Then
            #expect(cache["key"] == otherBlob)
        }
    }

    @Test func replaceFlushed() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        cache.withSuspendedIO {
            cache["key"] = otherBlob
            #expect(cache.contents.count == 1)
            // Test that before flush we still have the old blob on disk,
            // but new blob in staging
            #expect((try? Data(contentsOf: cache.contents.first!)) == blob)
            #expect(cache["key"] == otherBlob)
        }

        // Flush and test that data on disk was updated.
        await cache.flush()
        #expect(cache.contents.count == 1)
        #expect((try? Data(contentsOf: cache.contents.first!)) == otherBlob)
        #expect(cache["key"] == otherBlob)
    }

    // MARK: Removal

    @Test func removeNonExistent() async {
        cache["key"] = nil
        await cache.flush()
        #expect(cache.contents.isEmpty)
    }

    // - Remove + write (new) staged -> remove from staging
    @Test func removeFromStaging() async {
        cache.withSuspendedIO {
            cache["key"] = blob
            cache["key"] = nil
            #expect(cache["key"] == nil)
        }
        await cache.flush()
        #expect(cache["key"] == nil)
    }

    // - Remove + write (new) staged -> remove from staging
    @Test func removeReplaced() async {
        cache.withSuspendedIO {
            cache["key"] = blob
            cache["key"] = otherBlob
            cache["key"] = nil
        }
        await cache.flush()
        #expect(cache["key"] == nil)
        #expect(cache.contents.count == 0)
    }

    // - Remove + write (replace) staged -> schedule removal
    @Test func removeReplacedFlushed() async {
        cache["key"] = blob
        await cache.flush()

        cache.withSuspendedIO {
            cache["key"] = otherBlob
            cache["key"] = nil
            #expect(cache["key"] == nil)
            #expect((try? Data(contentsOf: cache.contents.first!)) == blob)
        }

        await cache.flush() // Should still perform deletion of "blob"
        #expect(cache.contents.count == 0)
    }

    // - Remove + flushed -> schedule removal
    @Test func removeFlushed() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        cache.withSuspendedIO {
            cache["key"] = nil
            #expect(cache["key"] == nil)
            // Still have data in cache
            #expect(cache.contents.count == 1)
            #expect((try? Data(contentsOf: cache.contents.first!)) == blob)
        }
        await cache.flush()

        #expect(cache["key"] == nil)

        // IO performed
        #expect(cache.contents.count == 0)
    }

    // - Remove + removal staged -> noop
    @Test func removeWhenRemovalAlreadyScheduled() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        // When
        cache["key"] = nil
        cache["key"] = nil
        await cache.flush()

        // Then
        #expect(cache.contents.count == 0)
    }

    @Test func removeAndThenReplace() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        // When
        cache["key"] = nil
        cache["key"] = blob
        await cache.flush()

        // Then
        #expect(cache["key"] == blob)
        #expect(cache.contents.count == 1)
        #expect((try? Data(contentsOf: cache.contents.first!)) == blob)
    }

    // MARK: Remove All

    @Test func removeAll() {
        cache.withSuspendedIO {
            // Given
            cache["key"] = blob

            // When
            cache.removeAll()

            // Then
            #expect(cache["key"] == nil)
        }
    }

    @Test func removeAllFlushed() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        // When
        cache.withSuspendedIO {
            cache.removeAll()
            #expect(cache["key"] == nil)
        }
    }

    @Test func removeAllFlushedAndFlush() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        // When
        cache.removeAll()
        await cache.flush()

        // Then
        #expect(cache["key"] == nil)
        #expect(cache.contents.count == 0)
    }

    @Test func removeAllAndAdd() async {
        // Given
        cache.withSuspendedIO {
            cache["key"] = blob

            // When
            cache.removeAll()
            cache["key"] = blob

            // Then
            #expect(cache["key"] == blob)
        }

        // Then the removal reaches the disk before the write that follows it
        await cache.flush()
        #expect(cache.contents == [cache.url(for: "key")].compactMap { $0 })
    }

    @Test func removeAllTwice() {
        // Given
        cache.withSuspendedIO {
            cache["key"] = blob

            // When
            cache.removeAll()
            cache["key"] = blob
            cache.removeAll()

            // Then
            #expect(cache["key"] == nil)
        }
    }

    // MARK: DataCaching

    @Test func getCachedDataHitFromStaging() {
        // Given data that is only in the staging area
        cache.withSuspendedIO {
            cache["key"] = blob

            // When/Then
            let data = cache.cachedData(for: "key")
            #expect(data == blob)
        }
    }

    @Test func getCachedData() async {
        // Given
        cache["key"] = blob
        await cache.flush()

        // When/Then
        let data = cache.cachedData(for: "key")
        #expect(data == blob)
    }

    @Test(arguments: [1, 16 * 1024, 3_000_000])
    func dataIsReadBackUnchanged(count: Int) async throws {
        // GIVEN data on disk, and nothing staged to return instead
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        cache["key"] = data
        await cache.flush()
        #expect(cache.stagedSize == 0)

        // WHEN/THEN
        #expect(cache.cachedData(for: "key") == data)
    }

    @Test func emptyFileIsReadAsEmptyData() throws {
        try Data().write(to: #require(cache.url(for: "key")))

        #expect(cache.cachedData(for: "key") == Data())
        #expect(cache.containsData(for: "key"))
    }

    @Test func missingFileIsNotFound() {
        #expect(cache.cachedData(for: "key") == nil)
        #expect(!cache.containsData(for: "key"))
    }

    @Test func directoryIsNotReadAsData() throws {
        try FileManager.default.createDirectory(at: #require(cache.url(for: "key")), withIntermediateDirectories: false)

        #expect(cache.cachedData(for: "key") == nil)
    }

    /// The lookups build the path themselves, and the writes go through `url(for:)`.
    @Test func dataIsFoundWhenThePathHasSpecialCharacters() async throws {
        // GIVEN
        let root = makeUniqueDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try DataCache(
            path: root.appendingPathComponent("a b%20#?é", isDirectory: true),
            filenameGenerator: { $0 }
        )
        let key = "image 1%2F#?é.jpg"

        // WHEN
        cache[key] = blob
        await cache.flush()

        // THEN
        #expect(cache.cachedData(for: key) == blob)
        #expect(cache.containsData(for: key))
    }

    @Test func readingDataUpdatesTheAccessDate() async throws {
        // GIVEN an entry with a stale access date
        cache["key"] = blob
        await cache.flush()
        let past = Date().addingTimeInterval(-1000)
        try cache.setAccessDate(past, for: "key")

        // WHEN
        #expect(cache.cachedData(for: "key") == blob)
        await cache.flush() // The update runs on the I/O queue

        // THEN
        #expect(cache.accessDateUpdateCount == 1)
        #expect(try cache.accessDate(for: "key") > past)
    }

    @Test func theAccessDateUpdatesWithinTheFlushIntervalAreCoalesced() async {
        // GIVEN an entry on disk and an interval long enough that the drain
        // can't run within it
        cache["key"] = blob
        await cache.flush()
        cache.flushInterval = .seconds(20)

        // WHEN it is read repeatedly
        for _ in 0..<10 {
            #expect(cache.cachedData(for: "key") == blob)
        }
        await cache.flush()

        // THEN the reads perform a single update between them
        #expect(cache.accessDateUpdateCount == 1)
    }

    @Test func theAccessDateIsUpdatedAgainByTheReadsThatFollowTheDrain() async {
        // GIVEN an entry that was already read once
        cache["key"] = blob
        await cache.flush()
        _ = cache.cachedData(for: "key")
        await cache.flush()

        // WHEN it is read again
        _ = cache.cachedData(for: "key")
        await cache.flush()

        // THEN the date doesn't go stale for as long as the entry is in use
        #expect(cache.accessDateUpdateCount == 2)
    }

    @Test func theAccessDateIsRefreshedWithoutAnExplicitFlush() async throws {
        // GIVEN an entry on disk and an interval short enough to keep the test quick
        cache["key"] = blob
        await cache.flush()
        cache.flushInterval = .milliseconds(10)

        // WHEN the read is the only thing that needs to reach the disk
        _ = cache.cachedData(for: "key")

        // THEN the drain gets to it on its own
        await waitUntil { cache.accessDateUpdateCount > 0 }
    }

    @Test func readingDataFromStagingDoesNotUpdateTheAccessDate() async {
        // GIVEN data that is only in the staging area
        cache.withSuspendedIO {
            cache["key"] = blob

            // WHEN/THEN there is no file to update
            #expect(cache.cachedData(for: "key") == blob)
        }
        await cache.flush()
        #expect(cache.accessDateUpdateCount == 0)
    }

    // MARK: Flush

    @Test func flush() async {
        // Given
        cache.withSuspendedIO {
            cache["key"] = blob
        }

        // When
        await cache.flush()

        // Then
        #expect(cache.contents == [cache.url(for: "key")].compactMap { $0 })
    }

    @Test func flushWritesTheChangesTheDrainHasNotPickedUpYet() async {
        // GIVEN two changes staged behind an interval the automatic drain is
        // still waiting through
        cache.flushInterval = .seconds(20)
        cache["key1"] = blob
        cache["key2"] = otherBlob

        // WHEN
        await cache.flush()

        // THEN the flush performed the work itself instead of waiting for the
        // automatic drain to get to it
        #expect(cache.contents.count == 2)
    }

    @Test func flushReturnsUnderSustainedWriteTraffic() async {
        // GIVEN a steady stream of writes that never lets the cache go idle.
        // The keys are recycled so that the traffic can't grow the cache
        // without a bound for as long as the test runs.
        let cache = self.cache
        let traffic = Task.detached {
            var index = 0
            while !Task.isCancelled {
                cache["traffic\(index % trafficKeyCount)"] = blob
                index += 1
                await Task.yield()
            }
        }
        cache["key"] = blob

        // WHEN
        let didReturn = TestExpectation()
        let flush = Task {
            await cache.flush() // Must return instead of chasing the traffic
            didReturn.fulfill()
        }

        // THEN it returns while the traffic is still going
        await didReturn.wait(timeout: .seconds(10))
        #expect(cache.containsData(for: "key"))
        traffic.cancel()
        _ = await traffic.value
        await flush.value
        await cache.flush() // Drain what the traffic left behind
    }

    @Test func concurrentFlushesAllReturn() async {
        // GIVEN
        let cache = self.cache
        cache.flushInterval = .seconds(20)
        cache["key1"] = blob
        cache["key2"] = otherBlob

        // WHEN two flushes are pending at the same time
        async let first: Void = cache.flush()
        async let second: Void = cache.flush()
        _ = await (first, second)

        // THEN
        #expect(cache.contents.count == 2)
    }

    // MARK: Throttling

    @Test func stagedChangesAreDrainedWithoutAnExplicitFlush() async throws {
        // GIVEN an interval short enough to keep the test quick
        cache.flushInterval = .milliseconds(10)

        // WHEN
        cache["key"] = blob

        // THEN the drain gets to it on its own once the interval is over
        await waitUntil { !cache.contents.isEmpty }
        #expect(cache.contents == [cache.url(for: "key")].compactMap { $0 })
    }

    @Test func writesWithinTheFlushIntervalAreCoalesced() async {
        // GIVEN an interval long enough that the drain can't run within it
        cache.flushInterval = .seconds(20)

        // WHEN
        cache["key1"] = blob
        cache["key2"] = otherBlob

        // THEN the changes wait in the staging area instead of reaching the
        // disk one by one
        #expect(cache.contents.isEmpty)
        #expect(cache.cachedData(for: "key1") == blob)

        // AND an explicit flush isn't held up by the interval
        await cache.flush()
        #expect(cache.contents.count == 2)
    }

    // MARK: Sweep

    @Test func sweep() async {
        // GIVEN
        let mb = 1024 * 1024 // allocated size is usually about 4 KB on APFS, so use 1 MB just to be sure
        cache.sizeLimit = mb * 3
        cache["key1"] = Data(repeating: 1, count: mb)
        cache["key2"] = Data(repeating: 1, count: mb)
        cache["key3"] = Data(repeating: 1, count: mb)
        cache["key4"] = Data(repeating: 1, count: mb)
        await cache.flush()

        // WHEN
        await cache.sweep()

        // THEN
        #expect(cache.totalSize == mb * 2)
    }

    @Test func sweepReducesTotalCount() async {
        // GIVEN - 5 entries, limit fits only 3
        let mb = 1024 * 1024
        cache.sizeLimit = mb * 3
        for i in 1...5 {
            cache["key\(i)"] = Data(repeating: UInt8(i), count: mb)
        }
        await cache.flush()

        // WHEN
        await cache.sweep()

        // THEN - at most 3 MB worth of entries remain
        #expect(cache.totalCount <= 3)
        #expect(cache.totalSize <= mb * 3)
    }

    @Test func sweepIsNoOpWhenUnderLimit() async {
        // GIVEN - total size well under the limit
        let mb = 1024 * 1024
        cache.sizeLimit = mb * 10
        cache["small1"] = Data(repeating: 1, count: mb)
        cache["small2"] = Data(repeating: 2, count: mb)
        await cache.flush()

        let countBefore = cache.totalCount

        // WHEN
        await cache.sweep()

        // THEN - nothing is removed
        #expect(cache.totalCount == countBefore)
    }

    @Test func sweepWaitsForThePendingWrites() async {
        // GIVEN - 5 entries staged but not flushed, limit fits only 3
        let mb = 1024 * 1024
        cache.sizeLimit = mb * 3
        for index in 1...5 {
            cache["key\(index)"] = Data(repeating: UInt8(index), count: mb)
        }

        // WHEN the sweep runs without an explicit flush first
        await cache.sweep()

        // THEN the writes reached the disk before the sweep measured the size
        #expect(cache.totalCount <= 3)
        #expect(cache.totalSize <= mb * 3)
    }

    @Test func sweepReturnsUnderSustainedWriteTraffic() async {
        // GIVEN a steady stream of writes that never lets the staging area
        // drain. The keys are recycled so that the traffic can't grow the cache
        // without a bound for as long as the test runs.
        let cache = self.cache
        let traffic = Task.detached {
            var index = 0
            while !Task.isCancelled {
                cache["traffic\(index % trafficKeyCount)"] = blob
                index += 1
                await Task.yield()
            }
        }

        // WHEN
        let didReturn = TestExpectation()
        let sweep = Task {
            await cache.sweep() // The writes must not starve the sweep
            didReturn.fulfill()
        }

        // THEN it returns while the traffic is still going
        await didReturn.wait(timeout: .seconds(10))
        traffic.cancel()
        _ = await traffic.value
        await sweep.value
        await cache.flush() // Drain what the traffic left behind
    }

    @Test func sweepRemovesTheLeastRecentlyUsedItems() async throws {
        // GIVEN four entries and a limit that fits two of them
        let mb = 1024 * 1024
        cache.sizeLimit = mb * 3 // The trim ratio takes it down to 2.1 MB
        for index in 1...4 {
            cache["key\(index)"] = Data(repeating: UInt8(index), count: mb)
        }
        await cache.flush()

        // The order the changes are written in isn't specified, so stamp the
        // access dates instead of relying on it: `key1` is the least recently
        // used, `key4` the most.
        try cache.stampAccessDates(inOrder: (1...4).map { "key\($0)" })

        // WHEN
        await cache.sweep()

        // THEN the two least recently used are the ones that go
        #expect(cache.containsData(for: "key4"))
        #expect(cache.containsData(for: "key3"))
        #expect(!cache.containsData(for: "key2"))
        #expect(!cache.containsData(for: "key1"))
    }

    @Test func sweepTrimsToTheTrimRatioAndNotToTheSizeLimit() async {
        // GIVEN 5 MB in a cache that goes down to 2 MB once it's over the limit
        let mb = 1024 * 1024
        cache.sizeLimit = mb * 4
        cache.trimRatio = 0.5
        for index in 1...5 {
            cache["key\(index)"] = Data(repeating: UInt8(index), count: mb)
        }
        await cache.flush()

        // WHEN
        await cache.sweep()

        // THEN it keeps removing past the point where it's back under the limit
        #expect(cache.totalSize <= mb * 2)
    }

    // MARK: Inspection

    @Test func containsData() async {
        // GIVEN
        cache["key"] = blob
        await cache.flush()

        // WHEN/THEN
        #expect(cache.containsData(for: "key"))
    }

    @Test func containsDataInStaging() {
        // GIVEN
        cache.withSuspendedIO {
            cache["key"] = blob

            // WHEN/THEN
            #expect(cache.containsData(for: "key"))
        }
    }

    @Test func containsDataAfterRemoval() async {
        // GIVEN
        cache["key"] = blob
        await cache.flush()

        cache.withSuspendedIO {
            cache["key"] = nil

            // WHEN/THEN
            #expect(!cache.containsData(for: "key"))
        }
    }

    @Test func totalCount() async {
        #expect(cache.totalCount == 0)

        cache["1"] = "1".data(using: .utf8)
        await cache.flush()

        #expect(cache.totalCount == 1)
    }

    @Test func totalSize() async {
        #expect(cache.totalSize == 0)

        cache["1"] = "1".data(using: .utf8)
        await cache.flush()

        #expect(cache.totalSize > 0)
    }

    @Test func totalAllocatedSize() async {
        #expect(cache.totalAllocatedSize == 0)

        cache["1"] = "1".data(using: .utf8)
        await cache.flush()

        // Depends on the file system.
        #expect(cache.totalAllocatedSize > 0)
    }

    // MARK: Resilience

    @Test func whenDirectoryDeletedCacheAutomaticallyRecreatesIt() async throws {
        cache["1"] = "2".data(using: .utf8)
        await cache.flush()

        try FileManager.default.removeItem(at: cache.path)

        cache["1"] = "2".data(using: .utf8)
        await cache.flush()

        let url = try #require(cache.url(for: "1"))
        let data = try Data(contentsOf: url)
        #expect(String(data: data, encoding: .utf8) == "2")
    }

    /// A read that misses the staging shortcut falls through to the disk on the
    /// caller's thread, which can run while the drain writes the same key. The
    /// write has to be atomic: one that truncates in place hands the reader a
    /// prefix of the file.
    @Test func concurrentReadNeverSeesAPartiallyWrittenFile() async throws {
        // Big enough that the write is not over before a reader can catch it.
        let size = 4 * 1024 * 1024
        let first = Data(repeating: 1, count: size)
        let second = Data(repeating: 2, count: size)

        cache["key"] = first
        await cache.flush()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { [cache] in
                    for _ in 0..<250 {
                        guard let data = cache["key"] else { continue }
                        // Both values are the same length, so a torn read is
                        // always short. Check the bytes too, in case it is not.
                        if data.count != size || (data != first && data != second) {
                            Issue.record("Read a partially written file: \(data.count) of \(size) bytes")
                            return
                        }
                    }
                }
            }
            group.addTask { [cache] in
                for index in 0..<60 {
                    cache["key"] = index.isMultiple(of: 2) ? second : first
                    await cache.flush()
                }
            }
        }
    }

    // MARK: Persistence

    @Test func flushedDataIsVisibleToANewInstanceAtTheSamePath() async throws {
        // GIVEN
        let path = makeUniqueDirectoryURL()
        let cache = try DataCache(path: path, filenameGenerator: { String($0.reversed()) })
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache["key"] = blob
        await cache.flush()

        // WHEN a separate instance opens the same directory
        let other = try DataCache(path: path, filenameGenerator: { String($0.reversed()) })

        // THEN
        #expect(other["key"] == blob)
        #expect(other.totalCount == 1)
    }

    // MARK: Default Filename Generator

    @Test func initWithPathUsingDefaultFilenameGenerator() async throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }

        cache["http://example.com/image.png"] = blob
        await cache.flush()

        #expect(cache.containsData(for: "http://example.com/image.png"))
        #expect(cache.filename(for: "http://example.com/image.png") != nil)
    }

    // MARK: Invalid Keys

    @Test func cachedDataForEmptyKey() throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }
        #expect(cache.cachedData(for: "") == nil)
    }

    @Test func containsDataForEmptyKey() throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }
        #expect(!cache.containsData(for: ""))
    }

    @Test func urlForEmptyKey() throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }
        #expect(cache.url(for: "") == nil)
    }

    @Test(arguments: ["", ".", ".."])
    func urlForFilenameThatIsNotAFile(filename: String) throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL(), filenameGenerator: { _ in filename })
        defer { try? FileManager.default.removeItem(at: cache.path) }
        #expect(cache.url(for: "key") == nil)
    }

    @Test func removeDataForKeyWithEmptyFilenameKeepsTheOtherEntries() async throws {
        let root = makeUniqueDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try DataCache(path: root.appendingPathComponent("cache", isDirectory: true), filenameGenerator: { $0 })
        cache.isSweepEnabled = false
        cache["a"] = blob
        await cache.flush()
        #expect(!cache.containsData(for: ""))

        // WHEN
        cache.removeData(for: "")
        await cache.flush()

        // THEN
        #expect(cache["a"] == blob)
    }

    @Test func removeDataForKeyWithDotDotFilenameKeepsTheParentDirectory() async throws {
        let root = makeUniqueDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try DataCache(path: root.appendingPathComponent("cache", isDirectory: true), filenameGenerator: { $0 })
        cache.isSweepEnabled = false
        let sibling = root.appendingPathComponent("sibling.txt")
        try blob!.write(to: sibling)
        #expect(!cache.containsData(for: ".."))

        // WHEN
        cache.removeData(for: "..")
        await cache.flush()

        // THEN
        #expect(FileManager.default.fileExists(atPath: sibling.path))
    }

    @Test func removeCachedImageForRequestWithoutURLKeepsTheDiskCache() async throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL(), filenameGenerator: { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) })
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.isSweepEnabled = false
        let pipeline = ImagePipeline {
            $0.dataCache = cache
            $0.dataLoader = MockDataLoader()
        }
        let request = ImageRequest(url: URL(string: "https://example.com/image.jpeg"))
        pipeline.cache.storeCachedData(blob!, for: request)
        await cache.flush()

        // WHEN
        pipeline.cache.removeCachedImage(for: ImageRequest(url: nil))
        await cache.flush()

        // THEN
        #expect(pipeline.cache.cachedData(for: request) == blob)
    }

    // MARK: Metadata

    @Test func scheduledSweepUpdatesMetadata() async throws {
        let expectation = TestExpectation()
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(0),
            onSweepCompleted: { expectation.fulfill() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        await expectation.wait()

        #expect(lastSweepDate(at: cache.path) != nil)
        _ = cache
    }

    @Test func manualSweepUpdatesMetadata() async throws {
        // WHEN performing the sweep manually
        await cache.sweep()

        // THEN it records the date the same way the scheduled one does
        let date = try #require(lastSweepDate(at: cache.path))
        #expect(Date().timeIntervalSince(date) < 5)
    }

    @Test func scheduledSweepIsSkippedAfterAManualOne() async throws {
        // GIVEN a cache swept manually
        let name = UUID().uuidString
        let cache = try DataCache(
            name: name,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .seconds(100), // Long enough to never fire during the test
            onSweepCompleted: {}
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        await cache.sweep()
        let dateAfterManualSweep = try #require(lastSweepDate(at: cache.path))

        // WHEN the app launches again shortly after and its first scheduled
        // sweep comes around
        let other = try DataCache(
            name: name,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .seconds(100), // The test performs the sweep itself
            onSweepCompleted: { Issue.record("the sweep ran within `sweepInterval` of the manual one") }
        )
        await other.performScheduledSweepForTesting()

        // THEN the launch sweep sees the recent one and skips, leaving the date be
        #expect(lastSweepDate(at: cache.path) == dateAfterManualSweep)
    }

    @Test func scheduledSweepIsSkippedWhenDisabled() async throws {
        // GIVEN
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .seconds(100), // The test performs the sweep itself
            onSweepCompleted: { Issue.record("the sweep ran with `isSweepEnabled` off") }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.isSweepEnabled = false

        // WHEN the scheduled sweep comes around
        await cache.performScheduledSweepForTesting()

        // THEN the sweep never ran, so it never stamped its metadata either
        #expect(!FileManager.default.fileExists(atPath: metadataURL(at: cache.path).path))
    }

    @Test func scheduledSweepRepeatsOnTheSweepInterval() async throws {
        // GIVEN a cache that sweeps every 50 ms
        let counter = EventCounter()
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(0),
            sweepInterval: 0.05,
            onSweepCompleted: { counter.increment() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }

        // THEN the sweeps keep coming instead of stopping after the first one
        await counter.wait(for: 3)
        cache.isSweepEnabled = false
    }

    /// A value that isn't a positive interval must not turn the timer into a loop
    /// that lists the directory and rewrites the metadata file as fast as it can.
    @Test(arguments: [0, -1] as [TimeInterval])
    func scheduledSweepDoesNotLoopWithoutAnInterval(sweepInterval: TimeInterval) async throws {
        // GIVEN
        let counter = EventCounter()
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(0),
            sweepInterval: sweepInterval,
            onSweepCompleted: { counter.increment() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }

        // WHEN the first sweep comes around
        await counter.wait(for: 1)
        try await Task.sleep(for: .milliseconds(200))

        // THEN the next one isn't scheduled right away
        #expect(counter.count == 1)
        cache.isSweepEnabled = false
    }

    @Test func periodicSweepTrimsTheDataWrittenAfterTheFirstSweep() async throws {
        // GIVEN a long-lived cache that has already performed its first sweep
        let mb = 1024 * 1024
        let counter = EventCounter()
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(0),
            sweepInterval: 0.05,
            onSweepCompleted: { counter.increment() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.sizeLimit = mb * 3
        await counter.wait(for: 1)

        // WHEN more data than the limit fits is written after that sweep
        for index in 1...5 {
            cache["key\(index)"] = Data(repeating: UInt8(index), count: mb)
        }
        await cache.flush()

        // THEN one of the sweeps that follow brings the cache back under it
        await counter.wait(for: counter.count + 2)
        #expect(cache.totalSize <= mb * 3)
        cache.isSweepEnabled = false
    }

    /// Runs on the real timer: a sweep it skips must still schedule the next one.
    @Test func scheduledSweepResumesWhenItIsReEnabled() async throws {
        // GIVEN a cache with the sweep turned off before the first one is
        // scheduled, and a few of the scheduled ones skipped
        let counter = EventCounter()
        let cache = try DataCache(
            name: UUID().uuidString,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(50),
            sweepInterval: 0.05,
            isSweepEnabled: false,
            onSweepCompleted: { counter.increment() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.count == 0)

        // WHEN it's turned back on
        cache.isSweepEnabled = true

        // THEN the sweeps that were skipped didn't take the schedule with them
        await counter.wait(for: 1)
        cache.isSweepEnabled = false
    }

    @Test func scheduledSweepRunsWhenTheLastOneIsOlderThanTheInterval() async throws {
        // GIVEN metadata from a sweep that predates `sweepInterval` (1800s)
        let path = makeUniqueCachesDirectoryURL()
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        try JSONEncoder().encode(SweepMetadata(lastSweepDate: Date(timeIntervalSinceNow: -3600))).write(to: metadataURL(at: path))

        // WHEN
        let expectation = TestExpectation()
        let cache = try DataCache(
            name: path.lastPathComponent,
            filenameGenerator: { String($0.reversed()) },
            sweepDelay: .milliseconds(0),
            onSweepCompleted: { expectation.fulfill() }
        )

        // THEN the stale date doesn't hold the sweep back. The default timeout:
        // the sweep is scheduled at `.utility`, which a busy simulator holds
        // back for longer than 5 seconds.
        await expectation.wait()
        _ = cache
    }

    @Test func scheduledSweepRunsWhenTheLastOneIsDatedInTheFuture() async throws {
        // GIVEN a cache over its size limit whose last sweep was recorded while
        // the clock was set a year ahead
        let name = UUID().uuidString
        let path = URL.cachesDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let metadata = SweepMetadata(lastSweepDate: Date(timeIntervalSinceNow: 365 * 24 * 3600))
        try JSONEncoder().encode(metadata).write(to: metadataURL(at: path))
        for index in 0..<4 {
            try Data(repeating: UInt8(index), count: 1024 * 1024)
                .write(to: path.appendingPathComponent("entry\(index)"))
        }

        // WHEN the app launches
        let expectation = TestExpectation()
        let cache = try DataCache(
            name: name,
            sweepDelay: .milliseconds(500), // Lets the size limit below land before the sweep reads it
            onSweepCompleted: { expectation.fulfill() }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.sizeLimit = 1024 * 1024

        // THEN the launch sweep runs, trims the cache, and repairs the date
        await expectation.wait() // The default timeout, as above
        #expect(cache.totalSize <= 1024 * 1024)
        let date = try #require(lastSweepDate(at: cache.path))
        #expect(Date().timeIntervalSince(date) < 5)
        cache.isSweepEnabled = false
    }

    // MARK: Sweep Edge Cases

    @Test func sweepWhenSizeUnderLimit() async throws {
        let cache = try DataCache(
            path: makeUniqueDirectoryURL(),
            filenameGenerator: { String($0.reversed()) }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.sizeLimit = 1024 * 1024 * 100
        cache["a"] = Data(repeating: 1, count: 100)
        await cache.flush()

        await cache.sweep()
        #expect(cache.containsData(for: "a"))
    }

    @Test func sweepWhenEmpty() async throws {
        let cache = try DataCache(
            path: makeUniqueDirectoryURL(),
            filenameGenerator: { String($0.reversed()) }
        )
        defer { try? FileManager.default.removeItem(at: cache.path) }
        await cache.sweep()
        #expect(cache.totalCount == 0)
    }

    // MARK: Large Data

    @Test func storeLargeData() async {
        // GIVEN - a 500 KB payload (well above typical image sizes used in other tests)
        let largeData = Data(repeating: 0xAB, count: 500_000)

        // WHEN
        cache["large-key"] = largeData
        await cache.flush()

        // THEN - data survives the flush and is retrieved intact
        let retrieved = cache.cachedData(for: "large-key")
        #expect(retrieved?.count == largeData.count)
    }

    @Test func storeLargeDataReplacedBySmallData() async {
        // GIVEN - write a large blob, then overwrite with a small blob
        let largeData = Data(repeating: 0xFF, count: 500_000)
        let smallData = Data(repeating: 0x01, count: 100)

        cache["key"] = largeData
        await cache.flush()

        cache["key"] = smallData
        await cache.flush()

        // THEN - the latest (small) payload wins
        let retrieved = cache.cachedData(for: "key")
        #expect(retrieved?.count == smallData.count)
    }

    // MARK: Store Data for Invalid Key

    @Test func storeDataForEmptyKeyIsNoOp() async throws {
        let cache = try DataCache(path: makeUniqueDirectoryURL())
        defer { try? FileManager.default.removeItem(at: cache.path) }
        cache.storeData(blob!, for: "")
        await cache.flush()

        #expect(cache.totalCount == 0)
    }

    // MARK: Staging Size Limit

    @Test func dataPastTheStagingLimitReachesTheDiskWithoutWaitingForTheInterval() async throws {
        // GIVEN an interval long enough that the drain can't run within it, and
        // no sweep, which would drain the staged changes after a few seconds
        cache.flushInterval = .seconds(20)
        cache.isSweepEnabled = false

        // WHEN a single entry takes the staged data to the default limit
        cache["key"] = Data(count: 16 * 1024 * 1024)

        // THEN it doesn't stay in memory for the rest of the interval
        let url = try #require(cache.url(for: "key"))
        await waitUntil(timeout: .seconds(8)) { FileManager.default.fileExists(atPath: url.path) }
        await waitUntil { cache.stagedSize == 0 }
        #expect(cache["key"]?.count == 16 * 1024 * 1024)
    }

    @Test func dataBelowTheStagingLimitWaitsForTheInterval() async throws {
        // GIVEN
        cache.flushInterval = .seconds(20)
        cache.stagingSizeLimit = 100

        // WHEN
        cache["key"] = Data(count: 99)
        try await Task.sleep(for: .milliseconds(50))

        // THEN the small writes still get to batch up
        #expect(cache.contents.isEmpty)
        #expect(cache.stagedSize == 99)
    }

    @Test func entriesThatPassTheStagingLimitTogetherAreWrittenTogether() async {
        // GIVEN an entry that is under the limit on its own
        cache.flushInterval = .seconds(20)
        cache.isSweepEnabled = false
        cache.stagingSizeLimit = 100
        cache["key1"] = Data(count: 60)

        // WHEN
        cache["key2"] = Data(count: 60)

        // THEN
        await waitUntil { cache.contents.count == 2 }
        await waitUntil { cache.stagedSize == 0 }
    }

    @Test func theStagedSizeCountsTheChangesTheStagingAreaHolds() async {
        cache.suspendIO()

        cache["key1"] = Data(count: 10)
        #expect(cache.stagedSize == 10)

        // An entry that is replaced stops counting
        cache["key1"] = Data(count: 4)
        #expect(cache.stagedSize == 4)

        cache["key2"] = Data(count: 3)
        #expect(cache.stagedSize == 7)

        // A removal holds no data, and replaces what it removes
        cache["key1"] = nil
        #expect(cache.stagedSize == 3)

        cache.removeAll()
        #expect(cache.stagedSize == 0)

        cache["key3"] = Data(count: 5)
        await cache.flush()
        #expect(cache.stagedSize == 0)
    }

    @Test func theStagingLimitDoesNotDrainWhileTheIOIsSuspended() async throws {
        // GIVEN
        cache.flushInterval = .seconds(20)
        cache.isSweepEnabled = false
        cache.stagingSizeLimit = 100

        // WHEN
        cache.withSuspendedIO {
            cache["key"] = Data(count: 100)
            #expect(cache.contents.isEmpty)
        }

        // THEN the limit is applied as soon as the I/O resumes
        await waitUntil { cache.contents.count == 1 }
    }

}
