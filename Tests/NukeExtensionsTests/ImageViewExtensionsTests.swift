// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
#if os(tvOS)
import TVUIKit
#endif
@testable import Nuke
@testable import NukeExtensions

#if os(iOS) || os(tvOS) || os(macOS) || os(visionOS)

@Suite(.timeLimit(.minutes(5))) @MainActor
struct ImageViewExtensionsTests {
    private let fixture = ImageViewFixture()
    var imageView: _ImageView { fixture.imageView }
    var observer: ImagePipelineObserver { fixture.observer }
    var imageCache: MockImageCache { fixture.imageCache }
    var dataLoader: MockDataLoader { fixture.dataLoader }
    var pipeline: ImagePipeline { fixture.pipeline }
    var options: ImageLoadingOptions { fixture.options }

    // MARK: - Loading

    @Test func imageLoaded() async {
        await loadImageExpectingSuccess(with: Test.request, options: options, into: imageView)
        #expect(imageView.image != nil)
    }

#if os(tvOS)
    @Test func imageLoadedToTVPosterView() async {
        let posterView = TVPosterView()
        await loadImageExpectingSuccess(with: Test.request, options: options, into: posterView)
        #expect(posterView.image != nil)
    }
#endif

    @Test func imageLoadedWithURL() async {
        let expectation = TestExpectation()
        NukeExtensions.loadImage(with: Test.url, options: options, into: imageView) { _ in
            expectation.fulfill()
        }
        await expectation.wait()
        #expect(imageView.image != nil)
    }

    @Test func loadImageWithNilRequest() async {
        imageView.image = Test.image

        let expectation = TestExpectation()
        let request: ImageRequest? = nil
        NukeExtensions.loadImage(with: request, options: options, into: imageView) {
            #expect($0.error == .imageRequestMissing)
            expectation.fulfill()
        }
        await expectation.wait()
        #expect(imageView.image == nil)
    }

    // MARK: - Managing Tasks

    @Test func taskReturned() {
        let task = NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        #expect(task != nil)
        #expect(task?.request.urlRequest == Test.request.urlRequest)
    }

    // MARK: - Prepare For Reuse

    @Test func viewPreparedForReuse() {
        imageView.image = Test.image
        NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        #expect(imageView.image == nil)
    }

    @Test func viewPreparedForReuseDisabled() {
        let image = Test.image
        imageView.image = image
        var options = options
        options.isPrepareForReuseEnabled = false
        NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        #expect(imageView.image == image)
    }

    // MARK: - Memory Cache

    @Test func memoryCacheUsed() {
        let image = Test.image
        imageCache[Test.request] = ImageContainer(image: image)
        NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        #expect(imageView.image == image)
    }

    @Test func memoryCacheDisabled() {
        imageCache[Test.request] = Test.container
        var request = Test.request
        request.options.insert(.disableMemoryCacheReads)
        NukeExtensions.loadImage(with: request, options: options, into: imageView)
        #expect(imageView.image == nil)
    }

    // MARK: - Completion and Progress Closures

    @Test func completionCalled() async {
        var didCallCompletion = false
        let expectation = TestExpectation()
        NukeExtensions.loadImage(
            with: Test.request,
            options: options,
            into: imageView,
            completion: { result in
                #expect(Thread.isMainThread)
                #expect(result.isSuccess)
                didCallCompletion = true
                expectation.fulfill()
            }
        )

        // Expect completion to be called asynchronously
        #expect(!didCallCompletion)
        await expectation.wait()
    }

    @Test func completionCalledImageFromCache() {
        // GIVEN the requested image stored in memory cache
        imageCache[Test.request] = Test.container

        var didCallCompletion = false
        NukeExtensions.loadImage(
            with: Test.request,
            options: options,
            into: imageView,
            completion: { result in
                // Expect completion to be called synchronously on the main thread
                #expect(Thread.isMainThread)
                #expect(result.isSuccess)
                didCallCompletion = true
            }
        )
        #expect(didCallCompletion)
    }

    @Test func progressHandlerCalled() async {
        // GIVEN
        dataLoader.results[Test.url] = .success(
            (Data(count: 20), URLResponse(url: Test.url, mimeType: "jpeg", expectedContentLength: 20, textEncodingName: nil))
        )

        var progressValues: [(Int64, Int64)] = []
        let expectation = TestExpectation()

        // WHEN loading an image into a view
        NukeExtensions.loadImage(
            with: Test.request,
            options: options,
            into: imageView,
            progress: { _, completed, total in
                // Expect progress to be reported, on the main thread
                #expect(Thread.isMainThread)
                progressValues.append((completed, total))
            },
            completion: { _ in
                expectation.fulfill()
            }
        )

        await expectation.wait()
        #expect(progressValues.count == 2)
        #expect(progressValues[0] == (10, 20))
        #expect(progressValues[1] == (20, 20))
    }

    // MARK: - Cancellation

    @Test func requestCancelled() async {
        dataLoader.isSuspended = true

        // Given an image view with an associated image task
        let startExpectation = TestExpectation(notification: ImagePipelineObserver.didStartTask, object: observer)
        NukeExtensions.loadImage(with: Test.url, options: options, into: imageView)
        await startExpectation.wait()

        // Expect the task to get cancelled
        // When asking Nuke to cancel the request for the view
        await notification(ImagePipelineObserver.didCancelTask, object: observer) {
            NukeExtensions.cancelRequest(for: imageView)
        }
    }

    @Test func requestCancelledWhenNewRequestStarted() async {
        dataLoader.isSuspended = true

        // Given an image view with an associated image task
        let startExpectation = TestExpectation(notification: ImagePipelineObserver.didStartTask, object: observer)
        NukeExtensions.loadImage(with: Test.url, options: options, into: imageView)
        await startExpectation.wait()

        // When starting loading a new image
        // Expect previous task to get cancelled
        let cancelExpectation = TestExpectation(notification: ImagePipelineObserver.didCancelTask, object: observer)
        NukeExtensions.loadImage(with: URL(string: "https://example.com/other.jpeg")!, options: options, into: imageView)
        await cancelExpectation.wait()
    }

    /// A cell configured again for the image it's still loading, such as
    /// after `reloadData`, keeps the download, and the task reports to the
    /// closures of the last call.
    @Test func loadingTheSameImageAgainKeepsTheRunningTask() async throws {
        // Given
        dataLoader.isSuspended = true
        var firstCalls: [String] = []
        let task = NukeExtensions.loadImage(
            with: Test.request,
            options: options,
            into: imageView,
            progress: { _, _, _ in firstCalls.append("progress") },
            completion: { _ in firstCalls.append("completion") }
        )
        let first = try #require(task)
        await waitUntil { dataLoader.createdTaskCount == 1 }

        // When
        var secondCalls: [String] = []
        let completed = TestExpectation()
        let second = NukeExtensions.loadImage(
            with: ImageRequest(url: Test.url, priority: .high),
            options: options,
            into: imageView,
            progress: { _, _, _ in secondCalls.append("progress") },
            completion: { result in
                secondCalls.append(result.isSuccess ? "completion" : "failure")
                completed.fulfill()
            }
        )

        // Then
        #expect(second === first)
        #expect(!first.isCancelled)
        #expect(first.priority == .high)

        // When
        dataLoader.isSuspended = false
        await completed.wait()

        // Then
        #expect(dataLoader.createdTaskCount == 1)
        #expect(firstCalls.isEmpty)
        #expect(secondCalls.last == "completion")
        #expect(secondCalls.filter { $0 == "completion" }.count == 1)
        #expect(secondCalls.contains("progress"))
        #expect(imageView.image != nil)
    }

    @Test func loadingTheSameImageFromAnotherPipelineRestarts() async throws {
        // Given
        dataLoader.isSuspended = true
        let task = NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        let first = try #require(task)

        // When
        var options = options
        options.pipeline = ImagePipeline { $0.dataLoader = MockDataLoader() }
        let second = NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)

        // Then
        #expect(second !== first)
        #expect(first.isCancelled)
    }

    @Test func loadingTheSameImageWithOtherProcessorsRestarts() async throws {
        // Given
        dataLoader.isSuspended = true
        let task = NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)
        let first = try #require(task)

        // When
        var options = options
        options.processors = [MockImageProcessor(id: "1")]
        let second = NukeExtensions.loadImage(with: Test.request, options: options, into: imageView)

        // Then
        #expect(second !== first)
        #expect(first.isCancelled)
    }

    @Test func requestCancelledWhenTargetGetsDeallocated() async {
        dataLoader.isSuspended = true

        // Wrap everything in autorelease pool to make sure that imageView
        // gets deallocated immediately.
        var localImageView: _ImageView? = _ImageView()
        let startExpectation = TestExpectation(notification: ImagePipelineObserver.didStartTask, object: observer)
        NukeExtensions.loadImage(with: Test.url, options: options, into: localImageView!)
        await startExpectation.wait()

        // Expect the task to be cancelled automatically
        // When the view is deallocated
        await notification(ImagePipelineObserver.didCancelTask, object: observer) {
            localImageView = nil
        }
    }
}

#endif
