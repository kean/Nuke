// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
import SwiftUI
@testable import Nuke
@testable import NukeUI

#if !os(watchOS)

@Suite(.serialized, .timeLimit(.minutes(5))) @MainActor
struct LazyImageTests {
    let dataLoader: MockDataLoader
    let pipeline: ImagePipeline

    init() {
        let dataLoader = MockDataLoader()
        self.dataLoader = dataLoader
        self.pipeline = ImagePipeline {
            $0.dataLoader = dataLoader
            $0.imageCache = MockImageCache()
            $0.dataCache = MockDataCache()
        }
    }

    // MARK: - Loading

    @Test func imageLoadedOnAppear() async throws {
        let completed = TestExpectation()
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onCompletion {
                    result.value = $0
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(try #require(result.value).isSuccess)
        withExtendedLifetime(host) {}
    }

    @Test func imageLoadedWithRequest() async throws {
        let completed = TestExpectation()
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)

        let host = ViewHost(Test.request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .onCompletion {
                    result.value = $0
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(try #require(result.value).isSuccess)
        withExtendedLifetime(host) {}
    }

    @Test func nilURLFailsWithRequestMissing() async throws {
        let completed = TestExpectation()
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)

        let host = ViewHost(nil as URL?) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onCompletion {
                    result.value = $0
                    completed.fulfill()
                }
        }
        await completed.wait()

        let received = try #require(result.value)
        let error = try #require(received.error)
        #expect(error == .imageRequestMissing)
        withExtendedLifetime(host) {}
    }

    @Test func nilRequestFailsWithRequestMissing() async throws {
        let completed = TestExpectation()
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)

        let host = ViewHost(nil as ImageRequest?) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .onCompletion {
                    result.value = $0
                    completed.fulfill()
                }
        }
        await completed.wait()

        let received = try #require(result.value)
        let error = try #require(received.error)
        #expect(error == .imageRequestMissing)
        withExtendedLifetime(host) {}
    }

    // MARK: - Content

    @Test func contentClosureObservesLoadingThenImage() async {
        let completed = TestExpectation()
        let states = Ref<[(isLoading: Bool, hasImage: Bool)]>([])

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url) { state in
                let _ = states.value.append((state.isLoading, state.image != nil))
                SwiftUI.Color.clear
            }
            .pipeline(pipeline)
            .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()
        await host.render(until: { states.value.contains { !$0.isLoading && $0.hasImage } })

        #expect(states.value.contains { $0.isLoading && !$0.hasImage })
        #expect(states.value.contains { !$0.isLoading && $0.hasImage })
    }

    @Test func contentClosureObservesError() async {
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))

        let completed = TestExpectation()
        let sawError = Ref(false)

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url) { state in
                let _ = { if state.error != nil { sawError.value = true } }()
                SwiftUI.Color.clear
            }
            .pipeline(pipeline)
            .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()
        await host.render(until: { sawError.value })

        #expect(sawError.value)
    }

    @Test func nilURLWithContentClosureReportsErrorToContent() async throws {
        let completed = TestExpectation()
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let sawError = Ref(false)

        let host = ViewHost(nil as URL?) { url in
            LazyImage(url: url, transaction: Transaction(animation: .default)) { state in
                let _ = { if state.error != nil { sawError.value = true } }()
                SwiftUI.Color.clear
            }
            .pipeline(pipeline)
            .onCompletion {
                result.value = $0
                completed.fulfill()
            }
        }
        await completed.wait()
        await host.render(until: { sawError.value })

        let received = try #require(result.value)
        let error = try #require(received.error)
        #expect(error == .imageRequestMissing)
        #expect(sawError.value)
    }

    @Test func defaultContentIsRendered() async {
        // The default content has no observable state, so this only verifies
        // that the view builds it and the request completes.
        let completed = TestExpectation()

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()
        await host.render()

        #expect(dataLoader.createdTaskCount == 1)
    }

    // MARK: - Memory Cache

    @Test func memoryCacheHitCompletesWithoutDownloading() async throws {
        pipeline.cache[Test.request] = Test.container

        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .onCompletion { result.value = $0 }
        }
        await host.render(until: { result.value != nil })

        let received = try #require(result.value)
        let response = try #require(received.value)
        #expect(response.cacheType == .memory)
        #expect(dataLoader.createdTaskCount == 0)
    }

    /// The update `onAppear` asks for would otherwise be the first one to
    /// show the image, after a body with a placeholder.
    @Test func memoryCacheHitIsShownByTheFirstBody() async throws {
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil && !state.isLoading && state.result?.isSuccess == true)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { result.value = $0 }
        }
        await host.render(until: { result.value != nil })
        await host.render()

        #expect(bodies.value.first == true)
        #expect(bodies.value.allSatisfy { $0 })
        #expect(try #require(result.value?.value).cacheType == .memory)
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    @Test func processorsOfTheModifierDecideWhichCachedImageIsShown() async throws {
        // The unprocessed image is cached, the processed one is not.
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let completed = TestExpectation()
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .processors([MockImageProcessor(id: "p1")])
            .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()

        #expect(bodies.value.first == false)
        withExtendedLifetime(host) {}
    }

    @Test func requestThatSkipsTheMemoryCacheIsNotShownByTheFirstBody() async throws {
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let completed = TestExpectation()
        let request = ImageRequest(url: Test.url, options: [.disableMemoryCacheReads])
        let host = ViewHost(request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()

        #expect(bodies.value.first == false)
        withExtendedLifetime(host) {}
    }

    /// Reading the disk cache takes a read and a decode, so the first body
    /// shows a placeholder, and the load reads it off the main thread.
    @Test func diskCacheHitIsNotReadByTheFirstBody() async throws {
        let dataCache = try #require(pipeline.configuration.dataCache as? MockDataCache)
        pipeline.cache.storeCachedData(Test.data, for: Test.request)
        dataCache.resetCounters()

        let firstBody = Ref<(hasImage: Bool, diskReads: Int)?>(nil)
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = firstBody.value = firstBody.value ?? (state.image != nil, dataCache.readCount)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { result.value = $0 }
        }
        await host.render(until: { result.value != nil })

        #expect(firstBody.value?.hasImage == false)
        #expect(firstBody.value?.diskReads == 0)
        #expect(try #require(result.value?.value).cacheType == .disk)
        withExtendedLifetime(host) {}
    }

    /// A preview only stands in until the load finishes, so it can't be
    /// reported as the result of one.
    @Test func previewInTheMemoryCacheIsNotShownByTheFirstBody() async throws {
        pipeline.cache[Test.request] = ImageContainer(image: Test.image, isPreview: true)

        let bodies = Ref<[Bool]>([])
        let completed = TestExpectation()
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.result != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()

        #expect(bodies.value.first == false)
        #expect(dataLoader.createdTaskCount == 1)
        withExtendedLifetime(host) {}
    }

    @Test func memoryCacheOfTheEnvironmentPipelineIsReadByTheFirstBody() async throws {
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .onCompletion { result.value = $0 }
            .imagePipeline(pipeline)
        }
        await host.render(until: { result.value != nil })

        #expect(bodies.value.first == true)
        #expect(try #require(result.value?.value).cacheType == .memory)
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    @Test func memoryCacheOfThePipelineOfTheViewWinsOverTheEnvironment() async throws {
        // The environment has the image, and the pipeline of the view doesn't.
        pipeline.cache[Test.request] = Test.container
        let own = ImagePipeline {
            $0.dataLoader = MockDataLoader()
            $0.imageCache = MockImageCache()
        }

        let bodies = Ref<[Bool]>([])
        let completed = TestExpectation()
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(own)
            .onCompletion { _ in completed.fulfill() }
            .imagePipeline(pipeline)
        }
        await completed.wait()

        #expect(bodies.value.first == false)
        withExtendedLifetime(host) {}
    }

    /// The load runs after the body. If it looked the image up again, it would
    /// find nothing and replace what's on screen with a placeholder.
    @Test func imageShownByTheFirstBodyStaysIfTheCacheLosesIt() async throws {
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let _ = bodies.value.append(state.image != nil && !state.isLoading)
                let _ = pipeline.cache[Test.request] = nil
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { result.value = $0 }
        }
        await host.render(until: { result.value != nil })
        await host.render()

        #expect(bodies.value.count > 1)
        #expect(bodies.value.allSatisfy { $0 })
        #expect(try #require(result.value?.value).cacheType == .memory)
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    /// The same goes for a live view: the body that gets the new request
    /// would otherwise draw the image of the previous one.
    @Test func memoryCacheHitIsShownByTheFirstBodyOfANewRequest() async throws {
        let second = ImageRequest(url: URL(string: "http://test.com/second.jpeg")!)
        let firstImage = ImageContainer(image: Test.rgbImage(width: 1, height: 1))
        let secondImage = ImageContainer(image: Test.rgbImage(width: 1, height: 1))
        pipeline.cache[Test.request] = firstImage
        pipeline.cache[second] = secondImage

        let bodies = Ref<[Bool]>([])
        let completions = Ref<[ImageRequest]>([])
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { state in
                let expected = request.url == second.url ? secondImage : firstImage
                let _ = bodies.value.append(state.imageContainer?.image === expected.image)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { result in
                if case .success(let response) = result { completions.value.append(response.request) }
            }
        }
        await host.render(until: { completions.value.count == 1 })
        await host.update(second, until: { completions.value.count == 2 })
        await host.render()

        #expect(bodies.value.allSatisfy { $0 })
        #expect(completions.value.map(\.url) == [Test.url, second.url])
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    @Test func memoryCacheHitIsShownByTheFirstBodyAfterANilRequest() async throws {
        pipeline.cache[Test.request] = Test.container

        let bodies = Ref<[Bool]>([])
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(nil as ImageRequest?) { request in
            LazyImage(request: request) { state in
                if request != nil {
                    let _ = bodies.value.append(state.image != nil)
                }
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { result.value = $0 }
        }
        await host.render(until: { result.value != nil })
        await host.update(Test.request, until: { result.value?.isSuccess == true })

        #expect(bodies.value.first == true)
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    /// A cell that scrolls away mid-load cancels it. If the image has reached
    /// the memory cache by the time the cell is back, it draws it first.
    ///
    /// The parent updates while the view is away, so a body runs before
    /// `onAppear`, as it does for a row whose data changed while it was off
    /// screen. A row that comes back unchanged doesn't run one.
    @Test func memoryCacheHitIsShownByTheFirstBodyAfterACancelledLoad() async throws {
        dataLoader.isSuspended = true

        let tasks = Ref<[ImageTask]>([])
        let bodies = Ref<[Bool]>([])
        let result = Ref<Result<ImageResponse, ImagePipeline.Error>?>(nil)
        let host = ViewHost(0) { _ in
            LazyImage(request: Test.request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .onStart { tasks.value.append($0) }
            .onCompletion { result.value = $0 }
        }
        await host.render(until: { !tasks.value.isEmpty })
        let imageTask = try #require(tasks.value.first)
        await host.hideContent(until: { imageTask.isCancelled })
        await host.render()

        pipeline.cache[Test.request] = Test.container
        bodies.value = []
        await host.update(1, until: { true })
        await host.showContent(until: { result.value != nil })
        await host.render()

        #expect(bodies.value.first == true)
        #expect(bodies.value.allSatisfy { $0 })
        #expect(try #require(result.value?.value).cacheType == .memory)
        #expect(tasks.value.count == 1)
        withExtendedLifetime(host) {}
    }

    /// The same goes for a load that failed: the cell is back, and it shows
    /// the image rather than the failure.
    @Test func memoryCacheHitReplacesAFailureByTheFirstBodyAfterTheViewReappears() async throws {
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))

        let bodies = Ref<[Bool]>([])
        let results = Ref<[Result<ImageResponse, ImagePipeline.Error>]>([])
        let host = ViewHost(0) { _ in
            LazyImage(request: Test.request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { results.value.append($0) }
        }
        await host.render(until: { results.value.count == 1 })
        await host.hideContent()

        pipeline.cache[Test.request] = Test.container
        bodies.value = []
        await host.update(1, until: { true })
        await host.showContent(until: { results.value.count == 2 })
        await host.render()

        #expect(results.value.first?.isSuccess == false)
        #expect(bodies.value.first == true)
        #expect(bodies.value.allSatisfy { $0 })
        #expect(try #require(results.value.last?.value).cacheType == .memory)
        withExtendedLifetime(host) {}
    }

    /// Nothing loads the request of a view on screen again, so an image that
    /// reaches the cache after its load failed would be drawn and never
    /// reported, and would go when the cache lets go of it.
    @Test func memoryCacheHitIsNotDrawnOverAFailureOnScreen() async throws {
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))

        let bodies = Ref<[Bool]>([])
        let completions = Ref(0)
        let host = ViewHost(0) { _ in
            LazyImage(request: Test.request) { state in
                let _ = bodies.value.append(state.image != nil)
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { _ in completions.value += 1 }
        }
        await host.render(until: { completions.value == 1 })

        pipeline.cache[Test.request] = Test.container
        bodies.value = []
        await host.update(1)

        #expect(!bodies.value.isEmpty)
        #expect(bodies.value.allSatisfy { !$0 })
        #expect(completions.value == 1)
        withExtendedLifetime(host) {}
    }

    /// The first body for a new request draws a response of its own, before
    /// the view model takes the request's priority.
    @Test func memoryCacheHitHasThePriorityOfItsRequest() async throws {
        var first = Test.request
        first.priority = .low
        var second = ImageRequest(url: URL(string: "http://test.com/second.jpeg")!)
        second.priority = .high
        pipeline.cache[first] = Test.container
        pipeline.cache[second] = Test.container

        let priorities = Ref<[ImageRequest.Priority?]>([])
        let completions = Ref(0)
        let host = ViewHost(first) { request in
            LazyImage(request: request) { state in
                if request.url == second.url {
                    let _ = priorities.value.append(state.result?.value?.request.priority)
                }
                EmptyView()
            }
            .pipeline(pipeline)
            .onCompletion { _ in completions.value += 1 }
        }
        await host.render(until: { completions.value == 1 })
        await host.update(second, until: { completions.value == 2 })
        await host.render()

        #expect(!priorities.value.isEmpty)
        #expect(priorities.value.allSatisfy { $0 == .high })
        withExtendedLifetime(host) {}
    }

    /// SwiftUI keeps an older value of `onChange` for as long as it compares
    /// equal to the new one. One that held the image drawn from the memory
    /// cache would keep it after the view and the cache have let go of it.
    @Test func memoryCacheHitIsReleasedOnceTheViewLetsGoOfIt() async throws {
        let second = ImageRequest(url: URL(string: "http://test.com/second.jpeg")!)
        let third = ImageRequest(url: URL(string: "http://test.com/third.jpeg")!)
        pipeline.cache[Test.request] = Test.container
        weak var image: PlatformImage?
        do {
            let secondImage = Test.rgbImage(width: 1, height: 1)
            image = secondImage
            pipeline.cache[second] = ImageContainer(image: secondImage)
        }

        let completions = Ref(0)
        let host = ViewHost(Test.request) { request in
            LazyImage(request: request) { _ in EmptyView() }
                .pipeline(pipeline)
                .onCompletion { _ in completions.value += 1 }
        }
        await host.render(until: { completions.value == 1 })
        await host.update(second, until: { completions.value == 2 })
        await host.render()
        #expect(image != nil)

        // The cache lets go of the image, and the view moves on to a request
        // that it has to load, which drops it from the view model.
        pipeline.cache[second] = nil
        dataLoader.isSuspended = true
        await host.update(third, until: { dataLoader.createdTaskCount == 1 })
        await host.render()

        #expect(image == nil)
        withExtendedLifetime(host) {}
    }

    @Test func memoryCacheHitIsShownByTheFirstBodyOfTheDefaultContent() async {
        pipeline.cache[Test.request] = ImageContainer(image: Test.rgbImage(width: 8, height: 8))

        let sizes = Ref<[CGSize]>([])
        let host = ViewHost(Test.request) { request in
            SizeRecorder(sizes: sizes) {
                LazyImage(request: request).pipeline(pipeline)
            }
        }
        await host.render()

        #expect(!sizes.value.isEmpty)
        #expect(sizes.value.allSatisfy { $0.width == 8 })
        withExtendedLifetime(host) {}
    }

    @Test func memoryCacheHitPlaysInTheFirstBodyOfTheDefaultContent() async {
        // The settings are the process's, so the next test gets them back.
        let settings = AnimatedImageAutoPlaySettings.shared
        let (isAutoPlayEnabled, isReduceMotionEnabled) = (settings.isAutoPlayEnabled, settings.isReduceMotionEnabled)
        defer { settings.update(isAutoPlayEnabled: isAutoPlayEnabled, isReduceMotionEnabled: isReduceMotionEnabled) }
        AnimatedImageAutoPlaySettings.allowPlayback()
        var container = ImageContainer(image: Test.rgbImage(width: 8, height: 8), data: Test.animatedGIF())
        container.animation = Test.animatedGIFSource()
        pipeline.cache[Test.request] = container

        let sizes = Ref<[CGSize]>([])
        let host = ViewHost(Test.request) { request in
            SizeRecorder(sizes: sizes) {
                LazyImage(request: request).pipeline(pipeline)
            }
        }
        await host.render()

        #expect(!sizes.value.isEmpty)
        #expect(sizes.value.allSatisfy { $0.width == 8 })
        #expect(host.firstView(ofType: AnimatedImageView.self) != nil)
    }

    /// Records the size of its content on every layout. It's how to tell what
    /// the default content drew, which takes no closure: an image is as large
    /// as it is, and the placeholder takes all the space it's offered. The
    /// first layout comes before `onAppear`, so it shows the first body.
    private struct SizeRecorder: Layout {
        let sizes: Ref<[CGSize]>

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews[0].sizeThatFits(proposal)
            sizes.value.append(size)
            return size
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: proposal)
        }
    }

    // MARK: - Callbacks

    @Test func onStartCalled() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        _ = try #require(task.value)
        withExtendedLifetime(host) {}
    }

    // MARK: - Pipeline

    @Test func customPipelineIsUsed() async {
        let customDataLoader = MockDataLoader()
        let customPipeline = ImagePipeline {
            $0.dataLoader = customDataLoader
            $0.imageCache = nil
        }

        let completed = TestExpectation()
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(customPipeline)
                .onCompletion { _ in completed.fulfill() }
        }
        await completed.wait()

        #expect(customDataLoader.createdTaskCount == 1)
        #expect(dataLoader.createdTaskCount == 0)
        withExtendedLifetime(host) {}
    }

    // MARK: - Processors

    @Test func processorsApplied() async {
        let completed = TestExpectation()
        let response = Ref<ImageResponse?>(nil)

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .processors([MockImageProcessor(id: "p1")])
                .onCompletion {
                    response.value = $0.value
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(response.value?.image.nk_test_processorIDs == ["p1"])
        withExtendedLifetime(host) {}
    }

    /// The modifier replaces the request's processors, where `FetchImage` and
    /// `LazyImageView` only fill in a request that has none.
    @Test func modifierProcessorsReplaceTheRequestProcessors() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])

        let completed = TestExpectation()
        let response = Ref<ImageResponse?>(nil)

        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors([MockImageProcessor(id: "p2")])
                .onCompletion {
                    response.value = $0.value
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(response.value?.image.nk_test_processorIDs == ["p2"])
        withExtendedLifetime(host) {}
    }

    /// Replacing the request's processors with `[]` removes them.
    @Test func emptyProcessorsClearRequestProcessors() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])

        let completed = TestExpectation()
        let response = Ref<ImageResponse?>(nil)

        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors([])
                .onCompletion {
                    response.value = $0.value
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(response.value?.image.nk_test_processorIDs == [])
        withExtendedLifetime(host) {}
    }

    /// `nil` keeps the request's processors.
    @Test func nilProcessorsKeepRequestProcessors() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])

        let completed = TestExpectation()
        let response = Ref<ImageResponse?>(nil)

        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors(nil)
                .onCompletion {
                    response.value = $0.value
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(response.value?.image.nk_test_processorIDs == ["p1"])
        withExtendedLifetime(host) {}
    }

    /// The last call wins: `nil` takes back an earlier call and leaves the
    /// request's own processors.
    @Test func nilProcessorsTakeBackAnEarlierCall() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])

        let completed = TestExpectation()
        let response = Ref<ImageResponse?>(nil)

        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors([MockImageProcessor(id: "p2")])
                .processors(nil)
                .onCompletion {
                    response.value = $0.value
                    completed.fulfill()
                }
        }
        await completed.wait()

        #expect(response.value?.image.nk_test_processorIDs == ["p1"])
        withExtendedLifetime(host) {}
    }

    @Test func newRequestStartedWhenProcessorsChangeToNil() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])
        let responses = Ref<[ImageResponse]>([])
        let first = TestExpectation()
        let second = TestExpectation()

        let host = ViewHost([MockImageProcessor(id: "p2")] as [any ImageProcessing]?) { processors in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors(processors)
                .onCompletion {
                    responses.value.append(contentsOf: $0.value.map { [$0] } ?? [])
                    if responses.value.count == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        await host.update(nil)
        await second.wait()

        #expect(responses.value.map(\.image.nk_test_processorIDs) == [["p2"], ["p1"]])
    }

    @Test func newRequestStartedWhenProcessorsChangeFromNil() async {
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "p1")])
        let responses = Ref<[ImageResponse]>([])
        let first = TestExpectation()
        let second = TestExpectation()

        let host = ViewHost(nil as [any ImageProcessing]?) { processors in
            LazyImage(request: request)
                .pipeline(pipeline)
                .processors(processors)
                .onCompletion {
                    responses.value.append(contentsOf: $0.value.map { [$0] } ?? [])
                    if responses.value.count == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        await host.update([MockImageProcessor(id: "p2")])
        await second.wait()

        #expect(responses.value.map(\.image.nk_test_processorIDs) == [["p1"], ["p2"]])
    }

    // MARK: - Priority

    @Test func priorityApplied() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .priority(.high)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        #expect(try #require(task.value).priority == .high)
        withExtendedLifetime(host) {}
    }

    @Test func nilPriorityKeepsTheRequestPriority() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)

        let request = ImageRequest(url: Test.url, priority: .high)
        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .priority(nil)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        #expect(try #require(task.value).priority == .high)
        withExtendedLifetime(host) {}
    }

    /// The last call wins: `nil` takes back an earlier call and leaves the
    /// request's own priority.
    @Test func nilPriorityTakesBackAnEarlierCall() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)

        let request = ImageRequest(url: Test.url, priority: .high)
        let host = ViewHost(request) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .priority(.low)
                .priority(nil)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        #expect(try #require(task.value).priority == .high)
        withExtendedLifetime(host) {}
    }

    /// A priority change updates the running request: restarting it would
    /// discard what it has downloaded.
    @Test func priorityChangeUpdatesTheRunningRequest() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let tasks = Ref<[ImageTask]>([])
        let host = ViewHost(ImageRequest.Priority.normal) { priority in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .priority(priority)
                .onStart {
                    tasks.value.append($0)
                    started.fulfill()
                }
        }
        await started.wait()
        let task = try #require(tasks.value.first)

        await host.update(.high, until: { task.priority == .high })

        #expect(task.priority == .high)
        #expect(!task.isCancelled)
        #expect(tasks.value.count == 1)
    }

    @Test func requestPriorityChangeUpdatesTheRunningRequest() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let tasks = Ref<[ImageTask]>([])
        let host = ViewHost(ImageRequest(url: Test.url)) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .onStart {
                    tasks.value.append($0)
                    started.fulfill()
                }
        }
        await started.wait()
        let task = try #require(tasks.value.first)

        await host.update(ImageRequest(url: Test.url, priority: .high), until: { task.priority == .high })

        #expect(task.priority == .high)
        #expect(!task.isCancelled)
        #expect(tasks.value.count == 1)
    }

    /// A view reused for another image starts that image at its own priority,
    /// not the one the previous request left behind.
    @Test func newRequestLoadsAtItsOwnPriority() async throws {
        dataLoader.isSuspended = true

        let tasks = Ref<[ImageTask]>([])
        let started = TestExpectation()
        let host = ViewHost(ImageRequest(url: Test.url, priority: .high)) { request in
            LazyImage(request: request)
                .pipeline(pipeline)
                .onStart {
                    tasks.value.append($0)
                    started.fulfill()
                }
        }
        await started.wait()
        #expect(tasks.value.first?.priority == .high)

        let url = URL(string: "https://example.com/other.jpeg")
        await host.update(ImageRequest(url: url, priority: .low), until: { tasks.value.count == 2 })

        let task = try #require(tasks.value.last)
        #expect(task.request.url == url)
        #expect(task.priority == .low)
    }

    // MARK: - Disappear Behavior

    @Test func requestCancelledOnDisappearByDefault() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        let imageTask = try #require(task.value)
        #expect(!imageTask.isCancelled)

        await host.hideContent(until: { imageTask.isCancelled })

        #expect(imageTask.isCancelled)
    }

    @Test func requestCancelledWhenViewIsRemovedFromHierarchy() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onDisappear(nil)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        let imageTask = try #require(task.value)
        await host.removeContent(until: { imageTask.isCancelled })

        // The view model is released with the view, and its deinit cancels the task.
        #expect(imageTask.isCancelled)
    }

    @Test func requestPriorityLoweredOnDisappear() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onDisappear(.lowerPriority)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        let imageTask = try #require(task.value)
        #expect(imageTask.priority == .normal)

        await host.hideContent(until: { imageTask.priority == .veryLow })

        #expect(imageTask.priority == .veryLow)
        #expect(!imageTask.isCancelled)
    }

    @Test func requestNotCancelledWhenDisappearBehaviorIsNil() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let task = Ref<ImageTask?>(nil)
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onDisappear(nil)
                .onStart {
                    task.value = $0
                    started.fulfill()
                }
        }
        await started.wait()

        let imageTask = try #require(task.value)
        await host.hideContent()

        #expect(imageTask.priority == .normal)
        #expect(!imageTask.isCancelled)
    }

    @Test func priorityRestoredWhenViewReappears() async throws {
        dataLoader.isSuspended = true

        let started = TestExpectation()
        let tasks = Ref<[ImageTask]>([])
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onDisappear(.lowerPriority)
                .onStart {
                    tasks.value.append($0)
                    started.fulfill()
                }
        }
        await started.wait()

        let task = try #require(tasks.value.last)
        await host.hideContent(until: { task.priority == .veryLow })
        #expect(task.priority == .veryLow)

        // The request is still running, so reappearing picks it up instead of
        // restarting it and discarding what it has downloaded.
        await host.showContent(until: { task.priority == .normal })

        #expect(task.priority == .normal)
        #expect(!task.isCancelled)
        #expect(tasks.value.count == 1)
    }

    /// A request that ran off screen is only picked up if it comes from the
    /// pipeline the view uses now.
    @Test func requestRestartedWhenPipelineChangesOffScreen() async throws {
        dataLoader.isSuspended = true
        let otherDataLoader = MockDataLoader()
        otherDataLoader.isSuspended = true
        let otherPipeline = ImagePipeline {
            $0.dataLoader = otherDataLoader
            $0.imageCache = nil
        }

        let started = TestExpectation()
        let tasks = Ref<[ImageTask]>([])
        let host = ViewHost(pipeline) { pipeline in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .onDisappear(.lowerPriority)
                .onStart {
                    tasks.value.append($0)
                    started.fulfill()
                }
        }
        await started.wait()
        let task = try #require(tasks.value.first)

        await host.hideContent(until: { task.priority == .veryLow })
        await host.update(otherPipeline, until: { true })
        await host.showContent(until: { tasks.value.count == 2 })

        #expect(tasks.value.count == 2)
        #expect(task.isCancelled)
    }

    // MARK: - Request Changes

    @Test func newRequestStartedWhenURLChanges() async {
        let completions = Ref(0)
        let first = TestExpectation()
        let second = TestExpectation()

        let otherURL = URL(string: "https://example.com/other.jpeg")!
        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onCompletion { _ in
                    completions.value += 1
                    if completions.value == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        await host.update(otherURL)
        await second.wait()

        #expect(completions.value == 2)
        #expect(dataLoader.createdTaskCount == 2)
    }

    /// A new request reports to the callbacks the view has now, not to the
    /// ones it had when it appeared.
    @Test func newRequestUsesTheCurrentCallbacks() async {
        let starts = Ref<[Int]>([])
        let completions = Ref<[Int]>([])
        let first = TestExpectation()

        let otherURL = URL(string: "https://example.com/other.jpeg")!
        let host = ViewHost(1) { version in
            LazyImage(url: version == 1 ? Test.url : otherURL)
                .pipeline(pipeline)
                .onStart { _ in starts.value.append(version) }
                .onCompletion { _ in
                    completions.value.append(version)
                    first.fulfill()
                }
        }
        await first.wait()

        await host.update(2, until: { completions.value.count == 2 })

        #expect(starts.value == [1, 2])
        #expect(completions.value == [1, 2])
    }

    /// A parent that rebuilds the view with new callbacks for the same request
    /// changes nothing the view compares, so nothing calls `onChange`, and the
    /// running load still reports to the callbacks the view has now.
    @Test func runningRequestUsesTheCurrentCallbacks() async {
        dataLoader.isSuspended = true
        let completions = Ref<[Int]>([])
        let completed = TestExpectation()
        let host = ViewHost(1) { version in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .onCompletion { _ in
                    completions.value.append(version)
                    completed.fulfill()
                }
        }
        await host.render(until: { dataLoader.createdTaskCount == 1 })

        await host.update(2)
        dataLoader.isSuspended = false
        await completed.wait()

        #expect(completions.value == [2])
        #expect(dataLoader.createdTaskCount == 1)
        withExtendedLifetime(host) {}
    }

    /// The same goes for the transaction the image is displayed with.
    @Test func runningRequestUsesTheCurrentTransaction() async {
        dataLoader.isSuspended = true
        let animations = Ref<[Bool]>([])
        let completed = TestExpectation()
        let host = ViewHost(Transaction(animation: nil)) { transaction in
            LazyImage(url: Test.url, transaction: transaction) { state in
                TransactionRecorder(hasImage: state.image != nil) {
                    animations.value.append($0.animation != nil)
                }
            }
            .pipeline(pipeline)
            .onCompletion { _ in completed.fulfill() }
        }
        await host.render(until: { dataLoader.createdTaskCount == 1 })

        await host.update(Transaction(animation: .linear(duration: 0.1)))
        dataLoader.isSuspended = false
        await completed.wait()
        await host.render(until: { !animations.value.isEmpty })

        #expect(animations.value.first == true)
        withExtendedLifetime(host) {}
    }

    @Test func newRequestStartedWhenPipelineChanges() async {
        let otherDataLoader = MockDataLoader()
        let otherPipeline = ImagePipeline {
            $0.dataLoader = otherDataLoader
            $0.imageCache = nil
        }
        let completions = Ref(0)
        let first = TestExpectation()

        let host = ViewHost(pipeline) { pipeline in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .onCompletion { _ in
                    completions.value += 1
                    first.fulfill()
                }
        }
        await first.wait()

        await host.update(otherPipeline, until: { completions.value == 2 })

        #expect(completions.value == 2)
        #expect(otherDataLoader.createdTaskCount == 1)
    }

    @Test func noNewRequestWhenRequestIsUnchanged() async {
        let completions = Ref(0)
        let first = TestExpectation()

        let host = ViewHost(Test.url) { url in
            LazyImage(url: url)
                .pipeline(pipeline)
                .onCompletion { _ in
                    completions.value += 1
                    if completions.value == 1 { first.fulfill() }
                }
        }
        await first.wait()

        // Re-render with an equal request: the context is unchanged, so
        // `onChange` must not fire and no new load may start.
        await host.update(Test.url)
        await host.render()

        #expect(completions.value == 1)
        #expect(dataLoader.createdTaskCount == 1)
    }

    @Test func noNewRequestWhenProcessorsAreUnchanged() async {
        let completions = Ref(0)
        let first = TestExpectation()

        let host = ViewHost([MockImageProcessor(id: "p1")] as [any ImageProcessing]) { processors in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .processors(processors)
                .onCompletion { _ in
                    completions.value += 1
                    if completions.value == 1 { first.fulfill() }
                }
        }
        await first.wait()

        // Re-render with a new instance of an equal processor: the rebuilt
        // request isn't identical to the old one, so it misses the identity
        // fast path, but its processors compare equal by their identifiers,
        // so no new load may start.
        await host.update([MockImageProcessor(id: "p1")])
        await host.render()

        #expect(completions.value == 1)
        #expect(dataLoader.createdTaskCount == 1)
    }

    @Test func newRequestStartedWhenProcessorIdentifierChangesAfterItIsSet() async {
        let completions = Ref(0)
        let first = TestExpectation()
        let second = TestExpectation()
        let processor = MutableIdentifierProcessor(identifier: "p1")

        let host = ViewHost(0) { _ in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .processors([processor])
                .onCompletion { _ in
                    completions.value += 1
                    if completions.value == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        // A request compares the identifiers its processors had when they
        // were set, so the request rebuilt after the change is a new one.
        processor.identifier = "p2"
        await host.update(1)
        await second.wait()

        #expect(completions.value == 2)
    }

    @Test func newRequestStartedWhenProcessorsChange() async {
        let completions = Ref(0)
        let first = TestExpectation()
        let second = TestExpectation()

        let host = ViewHost([MockImageProcessor(id: "p1")] as [any ImageProcessing]) { processors in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .processors(processors)
                .onCompletion { _ in
                    completions.value += 1
                    if completions.value == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        await host.update([MockImageProcessor(id: "p2")])
        await second.wait()

        #expect(completions.value == 2)
    }

    @Test func newRequestStartedWhenThumbnailChanges() async throws {
        let starts = Ref(0)
        let results = Ref<[Result<ImageResponse, ImagePipeline.Error>]>([])
        let first = TestExpectation()
        let second = TestExpectation()

        let host = ViewHost(CGFloat(16)) { maxPixelSize in
            var request = ImageRequest(url: Test.url)
            request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: maxPixelSize)
            return LazyImage(request: request)
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
                .onCompletion {
                    results.value.append($0)
                    if results.value.count == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()
        let small = try #require(results.value.first?.value)
        #expect(max(small.image.sizeInPixels.width, small.image.sizeInPixels.height) == 16)

        await host.update(64, until: { starts.value == 2 })
        #expect(starts.value == 2)
        guard starts.value == 2 else { return }
        await second.wait()

        let large = try #require(results.value.last?.value)
        #expect(max(large.image.sizeInPixels.width, large.image.sizeInPixels.height) == 64)
    }

    @Test func newRequestStartedWhenScaleChanges() async throws {
        let starts = Ref(0)
        let results = Ref<[Result<ImageResponse, ImagePipeline.Error>]>([])
        let first = TestExpectation()
        let second = TestExpectation()

        let host = ViewHost(CGFloat(1)) { scale in
            var request = ImageRequest(url: Test.url)
            request.scale = scale
            return LazyImage(request: request)
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
                .onCompletion {
                    results.value.append($0)
                    if results.value.count == 1 { first.fulfill() } else { second.fulfill() }
                }
        }
        await first.wait()

        await host.update(2, until: { starts.value == 2 })
        #expect(starts.value == 2)
        guard starts.value == 2 else { return }
        await second.wait()

        #expect(try #require(results.value.last?.value).request.scale == 2)
    }

    // A request with a NaN compares unequal to itself, so every update would
    // look like a new request, and each load publishes the next update.
    @Test func noReloadWhenScaleIsNaN() async {
        let starts = Ref(0)
        let host = ViewHost(0) { _ in
            var request = ImageRequest(url: Test.url)
            request.scale = .nan
            return LazyImage(request: request)
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
        }
        await host.update(1)

        #expect(starts.value == 1)
    }

    @Test(arguments: [
        ImageProcessors.Rotate(degrees: .nan),
        ImageProcessors.Rotate(degrees: .infinity),
        ImageProcessors.Crop(rect: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), unit: .pixels),
        ImageProcessors.RoundedCorners(radius: .nan, unit: .pixels),
        ImageProcessors.RoundedCorners(radius: .infinity, unit: .pixels),
        ImageProcessors.Circle(border: .init(color: .red, width: .nan, unit: .pixels)),
        ImageProcessors.Circle(border: .init(color: .red, width: .infinity, unit: .pixels))
    ] as [any ImageProcessing])
    func noReloadWhenAProcessorIsNotFinite(processor: any ImageProcessing) async {
        let starts = Ref(0)
        let host = ViewHost(0) { _ in
            LazyImage(request: ImageRequest(url: Test.url, processors: [processor]))
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
        }
        await host.update(1)

        #expect(starts.value == 1)
    }

    @Test func noReloadWhenScaleChangesToNegativeZero() async {
        let starts = Ref(0)
        let host = ViewHost(CGFloat(0)) { scale in
            var request = ImageRequest(url: Test.url)
            request.scale = scale
            return LazyImage(request: request)
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
        }
        await host.update(-0.0)

        #expect(starts.value == 1)
    }

    @Test func noReloadWhenThumbnailSizeIsNaN() async {
        let starts = Ref(0)
        let host = ViewHost(0) { _ in
            var request = ImageRequest(url: Test.url)
            request.thumbnail = ImageRequest.ThumbnailOptions(size: CGSize(width: 300, height: CGFloat.nan), unit: .pixels)
            return LazyImage(request: request)
                .pipeline(pipeline)
                .onStart { _ in starts.value += 1 }
        }
        await host.update(1)

        #expect(starts.value == 1)
    }

    @Test func noNewRequestWhenPriorityChanges() async {
        let completions = Ref(0)
        let completed = TestExpectation()

        let host = ViewHost(ImageRequest.Priority.normal) { priority in
            LazyImage(url: Test.url)
                .pipeline(pipeline)
                .priority(priority)
                .onCompletion { _ in
                    completions.value += 1
                    completed.fulfill()
                }
        }
        await completed.wait()

        await host.update(.high, until: { true })
        await host.render()

        #expect(completions.value == 1)
        #expect(dataLoader.createdTaskCount == 1)
    }
}

/// Reports the transaction of every update that shows an image: a
/// representable is the one view that is handed it.
private struct TransactionRecorder {
    let hasImage: Bool
    let record: (Transaction) -> Void

    fileprivate func update(_ transaction: Transaction) {
        if hasImage { record(transaction) }
    }
}

#if os(macOS)
extension TransactionRecorder: NSViewRepresentable {
    func makeNSView(context: Context) -> HostedView { HostedView() }
    func updateNSView(_ view: HostedView, context: Context) { update(context.transaction) }
}
#else
extension TransactionRecorder: UIViewRepresentable {
    func makeUIView(context: Context) -> HostedView { HostedView() }
    func updateUIView(_ view: HostedView, context: Context) { update(context.transaction) }
}
#endif

/// A processor whose identifier can change after it's added to a request.
private final class MutableIdentifierProcessor: ImageProcessing, @unchecked Sendable {
    var identifier: String

    init(identifier: String) {
        self.identifier = identifier
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        image
    }
}

#endif
