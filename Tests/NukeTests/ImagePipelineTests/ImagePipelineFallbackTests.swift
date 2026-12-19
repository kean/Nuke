// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
import os
@testable import Nuke

/// `ImagePipeline.Delegate/fallbackRequest(for:pipeline:)`: what an image task
/// does when its load fails, and what that leaves in the caches.
@Suite(.timeLimit(.minutes(5)))
struct ImagePipelineFallbackTests {
    private let dataLoader: MockDataLoader
    private let imageCache: MockImageCache
    private let dataCache: MockDataCache

    private let primaryURL = Test.url
    private let mirrorURL = URL(string: "http://test.com/mirror.jpeg")!
    private let otherMirrorURL = URL(string: "http://test.com/other-mirror.jpeg")!
    private let lowDataURL = URL(string: "http://test.com/low-data.jpeg")!

    private let failure = Result<(Data, URLResponse), NSError>.failure(NSError(domain: "Test", code: 500))
    /// What `URLSession` fails with on a network in Low Data Mode.
    private let constrained = Result<(Data, URLResponse), NSError>.failure(NSError(
        domain: NSURLErrorDomain,
        code: URLError.notConnectedToInternet.rawValue,
        userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue]
    ))

    init() {
        self.dataLoader = MockDataLoader()
        self.imageCache = MockImageCache()
        self.dataCache = MockDataCache()
    }

    private func makePipeline(_ delegate: MockFallbackDelegate, _ configure: (inout ImagePipeline.Configuration) -> Void = { _ in }) -> ImagePipeline {
        ImagePipeline(delegate: delegate) {
            $0.dataLoader = dataLoader
            $0.imageCache = imageCache
            $0.dataCache = dataCache
            $0.isDiagnosticsEnabled = true
            configure(&$0)
        }
    }

    private func makePipeline(fallbackURLs urls: URL...) -> (ImagePipeline, MockFallbackDelegate) {
        let delegate = MockFallbackDelegate(urls: urls)
        return (makePipeline(delegate), delegate)
    }

    private func result(of task: ImageTask) async -> Result<ImageResponse, ImagePipeline.Error> {
        do {
            return .success(try await task.response)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Moving On

    @Test func fallbacksAreLoadedInOrderUntilOneLoads() async throws {
        // GIVEN a request whose load and first fallback fail
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL, otherMirrorURL)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = failure

        // WHEN
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        let response = try await task.response

        // THEN each is requested once, in order, and no further
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL, otherMirrorURL])
        // AND the response says what was loaded, and the task what was asked for
        #expect(response.request.url == otherMirrorURL)
        #expect(task.request.url == primaryURL)
        // AND the delegate was told about each failure
        let contexts = delegate.contexts
        #expect(contexts.map(\.fallbackCount) == [0, 1])
        #expect(contexts.map(\.failedRequest.url) == [primaryURL, mirrorURL])
        #expect(contexts.map(\.request.url) == [primaryURL, primaryURL])
        #expect(contexts.allSatisfy { $0.error.dataLoadingError != nil })
    }

    @Test func delegateIsNotAskedWhenTheRequestLoads() async throws {
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)

        let response = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        #expect(dataLoader.requestedURLs == [primaryURL])
        #expect(response.request.url == primaryURL)
        #expect(delegate.contexts.isEmpty)
    }

    @Test func taskFinishesOnce() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure

        // WHEN
        var finished = 0
        for await event in pipeline.imageTask(with: ImageRequest(url: primaryURL)).events {
            if case .finished(.success) = event {
                finished += 1
            } else if case .finished(.failure) = event {
                Issue.record("A failed load isn't the end of the task")
            }
        }

        // THEN
        #expect(finished == 1)
    }

    @Test func taskFailsWithTheErrorOfItsOwnRequest() async throws {
        // GIVEN every load fails, each differently
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = .failure(NSError(domain: "Test", code: 404))

        // WHEN
        let result = await result(of: pipeline.imageTask(with: ImageRequest(url: primaryURL)))

        // THEN
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])
        #expect(delegate.contexts.count == 2)
        guard case let .failure(.dataLoadingFailed(error)) = result else {
            Issue.record("Expected a failure, got \(result)")
            return
        }
        #expect((error as NSError).code == 500)
    }

    @Test func delegateCanDeclineToFallBack() async throws {
        // GIVEN
        let delegate = MockFallbackDelegate { _ in nil }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let result = await result(of: pipeline.imageTask(with: ImageRequest(url: primaryURL)))

        // THEN
        guard case let .failure(.dataLoadingFailed(error)) = result else {
            Issue.record("Expected a failure, got \(result)")
            return
        }
        #expect((error as NSError).code == 500)
        #expect(delegate.contexts.count == 1)
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    @Test func delegateCanSuspend() async throws {
        // GIVEN a delegate that awaits something before it answers, such as a
        // new signed URL from the server
        let delegate = MockFallbackDelegate { [mirrorURL] context in
            try? await Task.sleep(for: .milliseconds(10))
            return context.makeRequest(url: mirrorURL)
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let response = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        // THEN
        #expect(response.request.url == mirrorURL)
    }

    @Test func fallbacksCanBeOfEveryKind() async throws {
        // GIVEN fallbacks that are, in turn, a `URLRequest`, a fetch of data
        // that fails, a fetch of data, and a fetch of an image
        let data = Test.data
        let image = Test.container
        var urlRequest = URLRequest(url: mirrorURL)
        urlRequest.setValue("token", forHTTPHeaderField: "X-Token")
        let delegate = MockFallbackDelegate { [urlRequest] context in
            switch context.fallbackCount {
            case 0: context.makeRequest(urlRequest: urlRequest)
            case 1: ImageRequest(id: "failing", data: { throw URLError(.badServerResponse) })
            case 2: ImageRequest(id: "data", data: { data })
            default: nil
            }
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = failure

        // WHEN
        let first = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        // THEN
        #expect(dataLoader.requests.last?.value(forHTTPHeaderField: "X-Token") == "token")
        #expect(first.request.imageID == "data")

        // WHEN the fallback is an image, such as a placeholder
        let placeholder = MockFallbackDelegate { _ in ImageRequest(id: "placeholder", image: { image }) }
        let second = try await makePipeline(placeholder).imageTask(with: ImageRequest(url: mirrorURL)).response

        // THEN
        #expect(second.request.imageID == "placeholder")
    }

    @Test func requestWithoutURLFallsBack() async throws {
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)

        let response = try await pipeline.imageTask(with: ImageRequest(url: nil)).response

        #expect(dataLoader.requestedURLs == [mirrorURL])
        #expect(response.request.url == mirrorURL)
    }

    @Test func dataTaskFallsBack() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let (data, _) = try await pipeline.data(for: ImageRequest(url: primaryURL))

        // THEN
        #expect(!data.isEmpty)
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])
        #expect(dataCache.store[mirrorURL.absoluteString] != nil)
        #expect(dataCache.store[primaryURL.absoluteString] == nil)
    }

    @Test func pipelineWithoutDelegateFailsTheTask() async throws {
        // GIVEN
        let pipeline = ImagePipeline {
            $0.dataLoader = dataLoader
            $0.imageCache = nil
        }
        dataLoader.results[primaryURL] = failure

        // WHEN
        let result = await result(of: pipeline.imageTask(with: ImageRequest(url: primaryURL)))

        // THEN
        #expect((try? result.get()) == nil)
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    // MARK: - The Caches

    @Test func fallbackIsCachedUnderItsOwnKeys() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let request = ImageRequest(url: primaryURL)
        _ = try await pipeline.imageTask(with: request).response

        // THEN the fallback's bytes are under its key, and nothing is under the
        // key of the request that failed
        #expect(dataCache.store.keys.sorted() == [mirrorURL.absoluteString])
        #expect(imageCache.images.count == 1)
        #expect(pipeline.cache[ImageRequest(url: mirrorURL)] != nil)
        #expect(pipeline.cache[request] == nil)
        #expect(!pipeline.cache.containsCachedImage(for: request))
    }

    @Test func laterLoadsTryTheRequestAgain() async throws {
        // GIVEN a request that failed and a fallback that loaded
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let request = ImageRequest(url: primaryURL)
        _ = try await pipeline.imageTask(with: request).response
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])

        // WHEN it's loaded again
        let second = try await pipeline.imageTask(with: request).response

        // THEN the request is sent, and the fallback comes from the cache
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL, primaryURL])
        #expect(second.cacheType == .memory)
        #expect(second.request.url == mirrorURL)

        // WHEN the server is back
        dataLoader.results[primaryURL] = nil
        let third = try await pipeline.imageTask(with: request).response

        // THEN it wins, and it's what the next load finds
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL, primaryURL, primaryURL])
        #expect(third.request.url == primaryURL)
        #expect(dataCache.store[primaryURL.absoluteString] != nil)
    }

    @Test func customImageIDStaysWithTheRequest() async throws {
        // GIVEN a request with a custom ID, which is what the caches key it by
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let request = ImageRequest(url: primaryURL).with { $0.imageID = "custom" }

        // WHEN
        let response = try await pipeline.imageTask(with: request).response

        // THEN the fallback doesn't take over its entries
        #expect(response.request.imageID == mirrorURL.absoluteString)
        #expect(dataCache.store["custom"] == nil)
        #expect(pipeline.cache[request] == nil)
    }

    @Test func requestKeepsItsCacheOptionsOnTheFallback() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let request = ImageRequest(url: primaryURL, options: [.disableDiskCacheWrites, .disableMemoryCacheWrites])

        // WHEN
        _ = try await pipeline.imageTask(with: request).response

        // THEN
        #expect(dataCache.store.isEmpty)
        #expect(imageCache.images.isEmpty)
    }

    // MARK: - What a Made Request Keeps

    @Test func madeRequestIsProcessedLikeTheTasksRequest() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let request = ImageRequest(url: primaryURL, processors: [MockImageProcessor(id: "1")]).with {
            $0.scale = 2
            $0.userInfo["key"] = "value"
        }

        // WHEN
        let response = try await pipeline.imageTask(with: request).response

        // THEN
        #expect(response.image.nk_test_processorIDs == ["1"])
        #expect(response.request.scale == 2)
        #expect(response.request.userInfo["key"] as? String == "value")
        // AND it's under the key of the processed fallback
        #expect(pipeline.cache[ImageRequest(url: mirrorURL, processors: [MockImageProcessor(id: "1")]).with { $0.scale = 2 }] != nil)
    }

    @Test func madeRequestIsBasedOnTheTasksRequestNotTheLastFallback() async throws {
        // GIVEN a first fallback that drops the processors
        let delegate = MockFallbackDelegate { [mirrorURL, otherMirrorURL] context in
            switch context.fallbackCount {
            case 0: context.makeRequest(url: mirrorURL).with { $0.processors = [] }
            case 1: context.makeRequest(url: otherMirrorURL)
            default: nil
            }
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = failure

        // WHEN
        let request = ImageRequest(url: primaryURL, processors: [MockImageProcessor(id: "1")])
        let response = try await pipeline.imageTask(with: request).response

        // THEN the second has them again
        #expect(response.request.url == otherMirrorURL)
        #expect(response.image.nk_test_processorIDs == ["1"])
        #expect(delegate.contexts.last?.failedRequest.processors.isEmpty == true)
    }

    @Test @ImagePipelineActor func fallbackRunsAtThePriorityOfTheTask() async throws {
        // GIVEN a task that fell back while its priority was raised
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let queue = pipeline.configuration.dataLoadingQueue
        queue.isSuspended = true
        var task: ImageTask?
        let operations = await queue.waitForOperations(count: 1) {
            task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        }
        let operation = try #require(operations.first)
        await waitForPriorityChange(of: operation, to: .high) {
            task?.priority = .high
        }

        // WHEN
        let next = await queue.waitForOperations(count: 1) {
            queue.isSuspended = false
        }

        // THEN the fallback's download has it
        #expect(next.first?.priority == .high)
        _ = try await task?.response
    }

    // MARK: - What the Delegate Is Asked About

    @Test func emptyResponseFallsBack() async throws {
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = .success((Data(), URLResponse(url: primaryURL, mimeType: "jpeg", expectedContentLength: 0, textEncodingName: nil)))

        let response = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        #expect(response.request.url == mirrorURL)
    }

    @Test func dataThatCantBeDecodedFallsBack() async throws {
        // GIVEN a server that sends back a page and a `200`
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = .success((Data("<html></html>".utf8), Test.urlResponse))

        // WHEN
        let response = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        // THEN
        #expect(response.request.url == mirrorURL)
        guard case .decodingFailed = delegate.contexts.first?.error else {
            Issue.record("Expected decodingFailed, got \(String(describing: delegate.contexts.first?.error))")
            return
        }
    }

    @Test func downloadOverTheLimitFallsBack() async throws {
        // GIVEN a limit that the request exceeds and the fallback doesn't
        let delegate = MockFallbackDelegate(urls: [mirrorURL])
        let pipeline = makePipeline(delegate) { $0.maximumResponseDataSize = Test.data.count * 2 }
        dataLoader.results[primaryURL] = .success((Data(count: Test.data.count * 4), Test.urlResponse))

        // WHEN
        let response = try await pipeline.imageTask(with: ImageRequest(url: primaryURL)).response

        // THEN
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])
        #expect(response.request.url == mirrorURL)
    }

    @Test func requestThatMustNotLoadDoesntAsk() async throws {
        // GIVEN
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)
        let request = ImageRequest(url: primaryURL, options: [.returnCacheDataDontLoad])

        // WHEN
        let result = await result(of: pipeline.imageTask(with: request))

        // THEN
        guard case .failure(.dataMissingInCache) = result else {
            Issue.record("Expected dataMissingInCache, got \(result)")
            return
        }
        #expect(delegate.contexts.isEmpty)
        #expect(dataLoader.createdTaskCount == 0)
    }

    @Test func processorThatFailsDoesntAsk() async throws {
        // GIVEN a failure that another request would likely repeat
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)
        let request = ImageRequest(url: primaryURL, processors: [MockFailingProcessor()])

        // WHEN
        let result = await result(of: pipeline.imageTask(with: request))

        // THEN
        guard case .failure(.processingFailed) = result else {
            Issue.record("Expected processingFailed, got \(result)")
            return
        }
        #expect(delegate.contexts.isEmpty)
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    @Test func dataLoaderCancellationDoesntAsk() async throws {
        // GIVEN
        let (pipeline, delegate) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = .failure(NSError(domain: NSURLErrorDomain, code: URLError.cancelled.rawValue))

        // WHEN
        _ = await result(of: pipeline.imageTask(with: ImageRequest(url: primaryURL)))

        // THEN
        #expect(delegate.contexts.isEmpty)
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    @Test func fallbackThatFailsToProcessEndsTheTask() async throws {
        // GIVEN a fallback whose failure the delegate isn't asked about
        let delegate = MockFallbackDelegate { [mirrorURL] context in
            context.fallbackCount == 0 ? ImageRequest(url: mirrorURL, processors: [MockFailingProcessor()]) : nil
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let result = await result(of: pipeline.imageTask(with: ImageRequest(url: primaryURL)))

        // THEN the task fails with the error of its own request
        guard case let .failure(.dataLoadingFailed(error)) = result else {
            Issue.record("Expected a failure, got \(result)")
            return
        }
        #expect((error as NSError).code == 500)
        #expect(delegate.contexts.count == 1)
    }

    // MARK: - Cancellation

    @Test func cancellingTheTaskCancelsTheFallback() async throws {
        // GIVEN a task waiting for its fallback
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.isSuspended = true
        let didStart = TestExpectation(notification: MockDataLoader.DidStartTask, object: dataLoader)
        let task = pipeline.imageTask(with: ImageRequest(id: "failing", data: { throw URLError(.badServerResponse) }))
        await didStart.wait()

        // WHEN
        let didCancel = TestExpectation(notification: MockDataLoader.DidCancelTask, object: dataLoader)
        task.cancel()

        // THEN
        await didCancel.wait()
        guard case .failure(.cancelled) = await result(of: task) else {
            Issue.record("Expected a cancelled task")
            return
        }
    }

    @Test func cancellingTheTaskWhileTheDelegateDecidesLoadsNothing() async throws {
        // GIVEN a delegate that hasn't answered yet
        let asked = TestExpectation()
        let answered = TestExpectation()
        let gate = AsyncGate()
        let delegate = MockFallbackDelegate { [mirrorURL] context in
            asked.fulfill()
            await gate.wait()
            answered.fulfill()
            return context.makeRequest(url: mirrorURL)
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        await asked.wait()

        // WHEN
        task.cancel()
        guard case .failure(.cancelled) = await result(of: task) else {
            Issue.record("Expected a cancelled task")
            return
        }
        gate.open()
        await answered.wait()
        await drainPendingWork(isolation: ImagePipelineActor.shared)

        // THEN the answer is ignored
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    @Test func cancellingATaskWhoseRequestFailedRightAwayCancelsTheFallback() async throws {
        // GIVEN a request that fails from inside `subscribe`, before the
        // pipeline has stored the subscription it's about to replace
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.isSuspended = true
        let didStart = TestExpectation(notification: MockDataLoader.DidStartTask, object: dataLoader)
        let task = pipeline.imageTask(with: ImageRequest(url: nil))
        await didStart.wait()

        // WHEN
        let didCancel = TestExpectation(notification: MockDataLoader.DidCancelTask, object: dataLoader)
        task.cancel()

        // THEN
        await didCancel.wait()
    }

    @Test func invalidatingThePipelineStopsTheFallback() async throws {
        // GIVEN a task waiting for its first fallback
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL, otherMirrorURL)
        dataLoader.isSuspended = true
        let didStart = TestExpectation(notification: MockDataLoader.DidStartTask, object: dataLoader)
        let task = pipeline.imageTask(with: ImageRequest(id: "failing", data: { throw URLError(.badServerResponse) }))
        await didStart.wait()

        // WHEN
        pipeline.invalidate()

        // THEN it goes no further
        guard case .failure(.cancelled) = await result(of: task) else {
            Issue.record("Expected a cancelled task")
            return
        }
        #expect(dataLoader.requestedURLs == [mirrorURL])
    }

    // MARK: - Coalescing

    @Test func tasksShareTheLoadAndFallBackOnTheirOwn() async throws {
        // GIVEN two tasks for one image, which the delegate sends to different
        // mirrors
        let delegate = MockFallbackDelegate { context in
            guard context.fallbackCount == 0, let url = context.request.userInfo["mirror"] as? URL else { return nil }
            return context.makeRequest(url: url)
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure
        let first = ImageRequest(url: primaryURL).with { $0.userInfo["mirror"] = mirrorURL }
        let second = ImageRequest(url: primaryURL).with { $0.userInfo["mirror"] = otherMirrorURL }

        // WHEN
        let (firstTask, secondTask) = await withSuspendedDataLoading(for: pipeline, expectedCount: 2) {
            (pipeline.imageTask(with: first), pipeline.imageTask(with: second))
        }
        let firstResponse = try await firstTask.response
        let secondResponse = try await secondTask.response

        // THEN the request is loaded once, the delegate asked for each, and
        // each gets the fallback it was given
        #expect(dataLoader.requestedURLs.filter { $0 == primaryURL }.count == 1)
        #expect(dataLoader.requestedURLs.count == 3)
        #expect(delegate.contexts.count == 2)
        #expect(firstResponse.request.url == mirrorURL)
        #expect(secondResponse.request.url == otherMirrorURL)
    }

    @Test func tasksShareTheFallbackToo() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let (first, second) = await withSuspendedDataLoading(for: pipeline, expectedCount: 2) {
            (pipeline.imageTask(with: ImageRequest(url: primaryURL)), pipeline.imageTask(with: ImageRequest(url: primaryURL)))
        }
        _ = try await first.response
        _ = try await second.response

        // THEN
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])
    }

    @Test func taskWithoutFallbackFailsWhileTheOneItSharesWithFallsBack() async throws {
        // GIVEN
        let delegate = MockFallbackDelegate { [mirrorURL] context in
            context.request.userInfo["mirror"] == nil ? nil : context.makeRequest(url: mirrorURL)
        }
        let pipeline = makePipeline(delegate)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let (first, second) = await withSuspendedDataLoading(for: pipeline, expectedCount: 2) {
            (pipeline.imageTask(with: ImageRequest(url: primaryURL)), pipeline.imageTask(with: ImageRequest(url: primaryURL).with { $0.userInfo["mirror"] = true }))
        }
        let firstResult = await result(of: first)
        let secondResult = await result(of: second)

        // THEN
        #expect((try? firstResult.get()) == nil)
        #expect((try? secondResult.get()) != nil)
    }

    // MARK: - Prefetching

    @Test func prefetchingFallsBack() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let prefetcher = ImagePrefetcher(pipeline: pipeline)
        let didComplete = TestExpectation()
        prefetcher.didComplete = { didComplete.fulfill() }

        // WHEN
        prefetcher.startPrefetching(with: [ImageRequest(url: primaryURL)])
        await didComplete.wait()

        // THEN
        #expect(dataLoader.requestedURLs == [primaryURL, mirrorURL])
        #expect(pipeline.cache[ImageRequest(url: mirrorURL)] != nil)
    }

    // MARK: - Diagnostics

    @Test func metricsShowTheFallback() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL, otherMirrorURL)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = failure

        // WHEN
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = try await task.response

        // THEN the record has each move, and the error that caused it
        let metrics = try #require(task.metrics)
        let fallbacks = try #require(metrics.fallbacks)
        #expect(fallbacks.map(\.url) == [mirrorURL.absoluteString, otherMirrorURL.absoluteString])
        #expect(fallbacks.map(\.error.code) == ["dataLoadingFailed", "dataLoadingFailed"])
        #expect(fallbacks[0].at >= metrics.createdAt && fallbacks[0].at <= fallbacks[1].at)

        // AND the request and the outcome are of the task
        #expect(metrics.request.url == primaryURL.absoluteString)
        #expect(metrics.outcome == .success)
        #expect(metrics.error == nil)

        // AND the jobs are of all three requests, in order, with the failures
        let roots = metrics.jobs.filter { $0.kind == .loadImage }
        #expect(roots.count == 3)
        #expect(roots.map(\.outcome) == [.failure, .failure, .success])
        #expect(metrics.rootJobID == roots.last?.id)
    }

    @Test func metricsOfTheResultComeFromTheLastRequest() async throws {
        // GIVEN a request that sends a body before it turns out to be broken,
        // and a fallback already in the memory cache
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = .success((Data("<html></html>".utf8), Test.urlResponse))
        pipeline.cache[ImageRequest(url: mirrorURL)] = Test.container

        // WHEN
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = try await task.response

        // THEN
        let metrics = try #require(task.metrics)
        #expect(metrics.source == .memory)
        #expect(metrics.bytes == nil)
    }

    @Test func metricsOfATaskThatRanOutOfFallbacks() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        dataLoader.results[mirrorURL] = .failure(NSError(domain: "Test", code: 404))

        // WHEN
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = await result(of: task)

        // THEN
        let metrics = try #require(task.metrics)
        #expect(metrics.outcome == .failure)
        #expect(metrics.fallbacks?.count == 1)
        #expect(metrics.source == nil)
    }

    @Test func metricsOfATaskThatDidntFallBack() async throws {
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = try await task.response

        #expect(try #require(task.metrics).fallbacks == nil)
    }

    @Test func recordsPrintTheFallback() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure

        // WHEN
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = try await task.response
        let metrics = try #require(task.metrics)

        // THEN
        #expect(metrics.summary.contains("1 fallback"))
        let report = metrics.formatted(.plain)
        #expect(report.contains("fallback:"))
        #expect(report.contains(mirrorURL.absoluteString))
        #expect(report.contains("dataLoadingFailed"))
    }

    @Test func recordWithAFallbackRoundTrips() async throws {
        // GIVEN
        let (pipeline, _) = makePipeline(fallbackURLs: mirrorURL)
        dataLoader.results[primaryURL] = failure
        let task = pipeline.imageTask(with: ImageRequest(url: primaryURL))
        _ = try await task.response
        let metrics = try #require(task.metrics)

        // WHEN
        let decoded = try JSONDecoder().decode(ImageTask.Metrics.self, from: JSONEncoder().encode(metrics))

        // THEN
        #expect(decoded.fallbacks?.first?.url == mirrorURL.absoluteString)
        #expect(decoded.fallbacks?.first?.imageID == mirrorURL.absoluteString)
        #expect(decoded.fallbacks?.first?.error.code == "dataLoadingFailed")
    }

    // MARK: - Low Data Mode

    /// The delegate of the article: a smaller image when Low Data Mode kept
    /// the request off the network, and nothing otherwise.
    private func makeLowDataDelegate() -> MockFallbackDelegate {
        MockFallbackDelegate { [lowDataURL] context in
            guard context.error.isConstrainedNetworkFailure else { return nil }
            return context.makeRequest(url: lowDataURL)
        }
    }

    private func makeRequestKeptOffConstrainedNetworks() -> ImageRequest {
        var urlRequest = URLRequest(url: primaryURL)
        urlRequest.allowsConstrainedNetworkAccess = false
        return ImageRequest(urlRequest: urlRequest)
    }

    @Test func lowDataImageIsLoadedWhenTheNetworkIsConstrained() async throws {
        // GIVEN
        let pipeline = makePipeline(makeLowDataDelegate())
        dataLoader.results[primaryURL] = constrained

        // WHEN
        let response = try await pipeline.imageTask(with: makeRequestKeptOffConstrainedNetworks()).response

        // THEN the fallback goes out with constrained access, which is the
        // point of it
        #expect(dataLoader.requestedURLs == [primaryURL, lowDataURL])
        #expect(dataLoader.requests.map(\.allowsConstrainedNetworkAccess) == [false, true])
        #expect(response.request.url == lowDataURL)
        // AND it's cached as itself, so the next load on a normal network gets
        // the full image
        #expect(dataCache.store.keys.sorted() == [lowDataURL.absoluteString])
    }

    @Test func lowDataImageIsNotLoadedForOtherFailures() async throws {
        // GIVEN
        let pipeline = makePipeline(makeLowDataDelegate())
        dataLoader.results[primaryURL] = failure

        // WHEN
        let result = await result(of: pipeline.imageTask(with: makeRequestKeptOffConstrainedNetworks()))

        // THEN
        #expect((try? result.get()) == nil)
        #expect(dataLoader.requestedURLs == [primaryURL])
    }

    @Test func cachedImageIsServedInLowDataMode() async throws {
        // GIVEN the full image on disk
        let pipeline = makePipeline(makeLowDataDelegate())
        dataCache.store[primaryURL.absoluteString] = Test.data
        dataLoader.results[primaryURL] = constrained

        // WHEN
        let response = try await pipeline.imageTask(with: makeRequestKeptOffConstrainedNetworks()).response

        // THEN nothing is requested
        #expect(dataLoader.createdTaskCount == 0)
        #expect(response.request.url == primaryURL)
    }

    @Test func constrainedNetworkFailureIsRecognized() {
        let error = ImagePipeline.Error.dataLoadingFailed(error: URLError(.notConnectedToInternet, userInfo: [
            NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue
        ]))
        let expensive = ImagePipeline.Error.dataLoadingFailed(error: URLError(.notConnectedToInternet, userInfo: [
            NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.expensive.rawValue
        ]))

        #expect(error.isConstrainedNetworkFailure)
        #expect(!expensive.isConstrainedNetworkFailure)
        #expect(!ImagePipeline.Error.dataLoadingFailed(error: URLError(.notConnectedToInternet)).isConstrainedNetworkFailure)
        #expect(!ImagePipeline.Error.dataIsEmpty.isConstrainedNetworkFailure)
    }
}

/// What a constrained network does to a request through `URLSession`, short of
/// a network in Low Data Mode, which a test can't turn on.
@Suite(.timeLimit(.minutes(5)))
struct ImagePipelineLowDataModeSessionTests {
    @Test func failureFromURLSessionReachesTheDelegate() async throws {
        // GIVEN a server standing in for the system, which fails the request
        // that isn't allowed on the network
        let didAllowConstrainedAccess = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let primaryURL = StubURLProtocol.register { stub in
            didAllowConstrainedAccess.withLock { $0.append(stub.request.allowsConstrainedNetworkAccess) }
            stub.client?.urlProtocol(stub, didFailWithError: URLError(.notConnectedToInternet, userInfo: [
                NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue
            ]))
        }
        let lowDataURL = StubURLProtocol.register { stub in
            didAllowConstrainedAccess.withLock { $0.append(stub.request.allowsConstrainedNetworkAccess) }
            stub.respond(chunks: [Test.data])
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let delegate = MockFallbackDelegate { context in
            context.error.isConstrainedNetworkFailure ? context.makeRequest(url: lowDataURL) : nil
        }
        let pipeline = ImagePipeline(delegate: delegate) {
            $0.dataLoader = DataLoader(configuration: configuration)
            $0.imageCache = nil
        }

        // WHEN
        var urlRequest = URLRequest(url: primaryURL)
        urlRequest.allowsConstrainedNetworkAccess = false
        let response = try await pipeline.imageTask(with: ImageRequest(urlRequest: urlRequest)).response

        // THEN
        #expect(response.request.url == lowDataURL)
        #expect(didAllowConstrainedAccess.withLock { $0 } == [false, true])
    }
}

/// The request that ``ImagePipeline/FallbackContext/makeRequest(url:)`` makes.
@Suite struct ImagePipelineFallbackContextTests {
    private let mirrorURL = URL(string: "http://test.com/mirror.jpeg")!

    private func makeContext(for request: ImageRequest) -> ImagePipeline.FallbackContext {
        ImagePipeline.FallbackContext(request: request, failedRequest: request, error: .dataIsEmpty, fallbackCount: 0)
    }

    @Test func madeRequestKeepsEverythingButTheSourceAndTheImageID() {
        // GIVEN
        let processor = MockImageProcessor(id: "1")
        var request = ImageRequest(url: Test.url, processors: [processor], priority: .high, options: [.disableMemoryCache])
        request.imageID = "custom"
        request.scale = 2
        request.thumbnail = .init(maxPixelSize: 100)
        request.userInfo["key"] = "value"
        request.label = "feed"

        // WHEN
        let copy = makeContext(for: request).makeRequest(url: mirrorURL)

        // THEN
        #expect(copy.url == mirrorURL)
        #expect(copy.imageID == mirrorURL.absoluteString)
        #expect(copy.processorsIdentity == request.processorsIdentity)
        #expect(copy.processors.count == 1)
        #expect(copy.priority == .high)
        #expect(copy.options == [.disableMemoryCache])
        #expect(copy.scale == 2)
        #expect(copy.thumbnail == request.thumbnail)
        #expect(copy.userInfo["key"] as? String == "value")
        #expect(copy.label == "feed")
        // AND the request it was made from doesn't change
        #expect(request.url == Test.url)
        #expect(request.imageID == "custom")
    }

    @Test func madeRequestKeepsTheURLRequest() {
        // GIVEN
        var urlRequest = URLRequest(url: mirrorURL, cachePolicy: .reloadIgnoringLocalCacheData)
        urlRequest.setValue("token", forHTTPHeaderField: "X-Token")

        // WHEN
        let copy = makeContext(for: ImageRequest(url: Test.url)).makeRequest(urlRequest: urlRequest)

        // THEN
        #expect(copy.urlRequest == urlRequest)
        #expect(copy.imageID == mirrorURL.absoluteString)
    }

    @Test func madeRequestWithoutURL() {
        let copy = makeContext(for: ImageRequest(url: Test.url)).makeRequest(url: nil)

        #expect(copy.url == nil)
        #expect(copy.imageID == nil)
    }

    @Test func madeRequestFromAFetchClosure() {
        // GIVEN a task whose request isn't a URL
        let request = ImageRequest(id: "image", data: { Data() }, processors: [MockImageProcessor(id: "1")])

        // WHEN
        let copy = makeContext(for: request).makeRequest(url: mirrorURL)

        // THEN
        #expect(copy.url == mirrorURL)
        #expect(copy.imageID == mirrorURL.absoluteString)
        #expect(copy.processors.count == 1)
    }
}
