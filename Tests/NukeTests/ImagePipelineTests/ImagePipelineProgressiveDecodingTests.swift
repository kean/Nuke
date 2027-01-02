// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
@testable import Nuke

@Suite(.timeLimit(.minutes(5)))
struct ImagePipelineProgressiveDecodingTests {
    private let dataLoader: MockProgressiveDataLoader
    private let pipeline: ImagePipeline
    private let cache: MockImageCache
    private let processorsFactory: MockProcessorFactory

    init() {
        let dataLoader = MockProgressiveDataLoader()

        let cache = MockImageCache()
        let processorsFactory = MockProcessorFactory()

        self.dataLoader = dataLoader
        self.cache = cache
        self.processorsFactory = processorsFactory

        // We make two important assumptions with this setup:
        //
        // 1. Image processing is serial which means that all partial images are
        // going to be processed and sent to the client before the final image is
        // processed. So there's never going to be a situation where the final
        // image is processed before one of the partial images.
        //
        // 2. Each data chunk produced by a data loader always results in a new
        // scan. The way we split the data guarantees that.

        self.pipeline = dataLoader.makePipeline {
            $0.imageCache = cache
            $0.isStoringPreviewsInMemoryCache = true
        }
    }

    // MARK: - Basics

    @Test func progressiveDecoding() async throws {
        // Given
        // - An image which supports progressive decoding
        // - A pipeline with progressive decoding enabled

        // When
        var recordedPreviews: [ImageResponse] = []
        let task = pipeline.imageTask(with: Test.request)
        for try await preview in task.previews {
            // Then image previews are produced
            #expect(preview.container.isPreview)

            // Then the preview is stored in memory cache
            let cached = cache[Test.request]
            #expect(cached != nil)
            #expect(cached?.isPreview == true)
            #expect(cached?.image == preview.container.image)

            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then two scans are produced
        #expect(recordedPreviews.count == 2)

        // Then the final image is produced
        #expect(!response.container.isPreview)

        // Then the preview is overwritten with the final image in memory cache
        let cached = cache[Test.request]
        #expect(cached != nil)
        #expect(cached?.isPreview == false)
        #expect(cached?.image == response.image)
    }

    @Test func failedPartialImagesAreIgnored() async throws {
        // Given a decoder that fails to decode either of the two chunks of
        // partial data
        let registry = ImageDecoderRegistry()
        registry.register { _ in
            MockScriptedDecoder(failingPartialDecodes: [1, 2])
        }

        let pipeline = pipeline.reconfigured {
            $0.makeImageDecoder = { registry.decoder(for: $0) }
        }

        // When/Then
        let task = pipeline.imageTask(with: Test.request)

        // Subscribe to both streams synchronously before suspending to avoid a
        // race where the background task starts too late and misses the first
        // progress event (which is served automatically on the main queue).
        let dataLoader = self.dataLoader
        let progressEvents = task.progress
        let previewEvents = task.previews

        Task {
            for await _ in progressEvents {
                dataLoader.resume()
            }
        }

        var recordedPreviews: [ImageResponse] = []
        for try await preview in previewEvents {
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then partial images are never produced
        #expect(recordedPreviews.isEmpty)
        // Then the final image is produced
        #expect(!response.isPreview)
    }

    /// The cached data decode runs on the decoding queue for the asynchronous
    /// decoders, occupying the task's operation handle. When the decode fails
    /// and the task falls back to loading the image, the stale handle used to
    /// trip the progressive back-pressure guard and drop every preview.
    @Test func previewsAreDeliveredWhenTheCachedDataFailsToDecode() async throws {
        // Given a disk cache entry that the (asynchronous) decoder can't decode
        let dataCache = MockDataCache()
        let pipeline = pipeline.reconfigured {
            $0.dataCache = dataCache
            $0.makeImageDecoder = { _ in MockImageDecoder(name: "a") }
        }
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "_image_processor")])
        dataCache.store[pipeline.cache.makeDataCacheKey(for: request)] = Data("not an image".utf8)

        // When
        let task = pipeline.imageTask(with: request)

        let dataLoader = self.dataLoader
        let progressEvents = task.progress
        let previewEvents = task.previews

        Task {
            for await _ in progressEvents {
                dataLoader.resume()
            }
        }

        var recordedPreviews: [ImageResponse] = []
        for try await preview in previewEvents {
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then the previews are still delivered and the final image arrives
        #expect(!recordedPreviews.isEmpty)
        #expect(recordedPreviews.allSatisfy { $0.image.nk_test_processorIDs == ["_image_processor"] })
        #expect(!response.isPreview)
        #expect(response.image.nk_test_processorIDs == ["_image_processor"])
    }

    // MARK: - Image Processing

#if !os(macOS)
    @Test func partialImagesAreResized() async throws {
        // Given
        let image = PlatformImage(data: dataLoader.data)
        #expect(image?.cgImage?.width == 450)
        #expect(image?.cgImage?.height == 300)

        let request = ImageRequest(
            url: Test.url,
            processors: [ImageProcessors.Resize(size: CGSize(width: 45, height: 30), unit: .pixels)]
        )

        // When
        dataLoader.servesFirstChunkAutomatically = false
        var recordedPreviews: [ImageResponse] = []
        let task = pipeline.imageTask(with: request)
        let stream = task.previews
        dataLoader.resume()
        for try await preview in stream {
            #expect(preview.image.cgImage?.width == 45)
            #expect(preview.image.cgImage?.height == 30)
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then
        #expect(recordedPreviews.count == 2)
        #expect(response.image.cgImage?.width == 45)
        #expect(response.image.cgImage?.height == 30)
    }
#endif

    @Test func partialImagesAreProcessed() async throws {
        // Given
        let request = ImageRequest(url: Test.url, processors: [MockImageProcessor(id: "_image_processor")])

        // When
        dataLoader.servesFirstChunkAutomatically = false
        var recordedPreviews: [ImageResponse] = []
        let task = pipeline.imageTask(with: request)
        let stream = task.previews
        dataLoader.resume()
        for try await preview in stream {
            #expect(preview.image.nk_test_processorIDs.count == 1)
            #expect(preview.image.nk_test_processorIDs.first == "_image_processor")
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then
        #expect(recordedPreviews.count == 2)
        #expect(response.image.nk_test_processorIDs.count == 1)
        #expect(response.image.nk_test_processorIDs.first == "_image_processor")
    }

    @Test func progressiveDecodingDisabled() async throws {
        // Given
        var configuration = pipeline.configuration
        configuration.isProgressiveDecodingEnabled = false
        let pipeline = ImagePipeline(configuration: configuration)

        // When
        let task = pipeline.imageTask(with: Test.request)

        // Subscribe to both streams synchronously before suspending to avoid a
        // race where the background task starts too late and misses the first
        // progress event (which is served automatically on the main queue).
        let dataLoader = self.dataLoader
        let progressEvents = task.progress
        let previewEvents = task.previews
        Task {
            for await _ in progressEvents {
                dataLoader.resume()
            }
        }

        var recordedPreviews: [ImageResponse] = []
        for try await preview in previewEvents {
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then partial images are never produced
        #expect(recordedPreviews.isEmpty)
        #expect(!response.isPreview)
    }

    // MARK: Back Pressure

    @Test @ImagePipelineActor func backpressureImageDecoding() async throws {
        // GIVEN
        let pipeline = pipeline.reconfigured {
            $0.makeImageDecoder = { _ in MockImageDecoder(name: "a") }
        }

        let queue = pipeline.configuration.imageDecodingQueue
        queue.isSuspended = true

        let dataLoader = dataLoader
        let expectation = TestExpectation(queue: queue, count: 2)
        let task = pipeline.imageTask(with: ImageRequest(url: Test.url, processors: [ImageProcessors.Anonymous(id: "1", { $0 })]))
        let previewEvents = task.previews
        let progressEvents = task.progress
        Task {
            for await _ in previewEvents {
                dataLoader.resume()
            }
        }
        Task {
            for await _ in progressEvents {
                dataLoader.resume()
            }
        }
        await expectation.wait()

        // Then only 2 operations: 1 partial, 1 final
        #expect(expectation.operations.count == 2)

        queue.isSuspended = false
        let response = try await task.response
        #expect(!response.isPreview)
    }

    // MARK: Failures

    /// A pending progressive processing operation used to outlive the failed
    /// task, holding on to the decoded preview until the queue drained past it.
    @Test @ImagePipelineActor func pendingProcessingIsCancelledWhenTheTaskFails() async throws {
        // Given a decoder that produces previews, but fails on the final image
        let pipeline = pipeline.reconfigured {
            $0.makeImageDecoder = { _ in
                MockScriptedDecoder { _ in throw MockError(description: "decoder-failed") }
            }
        }

        // Given a suspended processing queue that keeps the preview processing pending
        let queue = pipeline.configuration.imageProcessingQueue
        queue.isSuspended = true

        // When the first scan is decoded and scheduled for processing
        let request = ImageRequest(url: Test.url, processors: [processorsFactory.make(id: "1")])
        let task = pipeline.imageTask(with: request)
        let operations = await queue.waitForOperations(count: 1) {}

        // When the download completes and the final image fails to decode
        dataLoader.resumeServingChunks(2)
        await #expect(throws: ImagePipeline.Error.self) {
            try await task.response
        }

        // Then the pending processing operation is cancelled and never runs
        #expect(operations.first?.isCancelled == true)
        queue.isSuspended = false
        await queue.waitUntilAllOperationsAreFinished()
        #expect(processorsFactory.numberOfProcessorsApplied == 0)
        #expect(cache[request] == nil)
    }

    /// The final image cancels the processing of a preview, but one that
    /// already runs can't be stopped. When it finished, it took the final
    /// image's operation with it, so cancelling the task no longer cancelled
    /// the processing of the final image.
    @Test @ImagePipelineActor func cancellingTheTaskCancelsTheFinalProcessingAfterASupersededPreview() async throws {
        // GIVEN the final image's processing waiting behind a preview's
        let processor = PreviewHoldingProcessor()
        defer { processor.releasePreview() }
        let queue = pipeline.configuration.imageProcessingQueue
        let expectation = TestExpectation(queue: queue, count: 2)
        let task = pipeline.imageTask(with: ImageRequest(url: Test.url, processors: [processor]))
        await processor.isHoldingPreview.wait()
        dataLoader.resumeServingChunks(2)
        await expectation.wait()
        let final = try #require(expectation.operations.last)

        // WHEN the preview finishes, and the task is cancelled before the
        // final image's processing starts
        queue.isSuspended = true
        processor.releasePreview()
        await waitUntil { queue.runningCount == 0 }
        task.cancel()

        // THEN
        await waitUntil(timeout: .seconds(2)) { final.isCancelled }
        queue.isSuspended = false
        await queue.waitUntilAllOperationsAreFinished()
    }

    // MARK: Memory Cache

    @Test func intermediateMemoryCachedResultsAreDelivered() async throws {
        // GIVEN intermediate result stored in memory cache
        let request = ImageRequest(url: Test.url, processors: [
            processorsFactory.make(id: "1"),
            processorsFactory.make(id: "2")
        ])
        let intermediateRequest = ImageRequest(url: Test.url, processors: [
            processorsFactory.make(id: "1")
        ])
        cache[intermediateRequest] = ImageContainer(image: Test.image, isPreview: true)

        pipeline.configuration.dataLoadingQueue.isSuspended = true // Make sure no data is loaded

        // WHEN/THEN the pipeline finds the first preview in the memory cache,
        // applies the remaining processors and delivers it
        let task = pipeline.imageTask(with: request)
        var recordedPreviews: [ImageResponse] = []
        for try await preview in task.previews {
            recordedPreviews.append(preview)
            break // Only need the first preview; data loading is suspended
        }

        #expect(recordedPreviews.count == 1)
        #expect(recordedPreviews.first?.image.nk_test_processorIDs == ["2"])
        #expect(recordedPreviews.first?.container.isPreview == true)
    }

    /// A reload that was cancelled after its first preview used to leave the
    /// preview in the memory cache in place of the final image.
    @Test func previewOfCancelledReloadDoesNotReplaceFinalImage() async throws {
        // Given a final image in the memory cache
        let image = Test.image
        cache[Test.request] = ImageContainer(image: image)

        // When a reload gets as far as its first preview and is cancelled
        let request = ImageRequest(url: Test.url, options: [.reloadIgnoringCachedData])
        let task = pipeline.imageTask(with: request)
        var recordedPreviews: [ImageResponse] = []
        for await preview in task.previews {
            recordedPreviews.append(preview)
            break
        }
        task.cancel()
        _ = try? await task.response

        // Then the reload still delivered its preview
        #expect(recordedPreviews.count == 1)

        // Then the final image is still in the memory cache
        let cached = cache[Test.request]
        #expect(cached?.isPreview == false)
        #expect(cached?.image === image)
    }

    @Test func finalImageOfReloadReplacesCachedImage() async throws {
        // Given a final image in the memory cache
        let image = Test.image
        cache[Test.request] = ImageContainer(image: image)

        // When the image is reloaded
        let request = ImageRequest(url: Test.url, options: [.reloadIgnoringCachedData])
        let task = pipeline.imageTask(with: request)
        var recordedPreviews: [ImageResponse] = []
        for await preview in task.previews {
            // Then the previews don't replace the cached image
            #expect(cache[Test.request]?.image === image)
            recordedPreviews.append(preview)
            dataLoader.resume()
        }
        let response = try await task.response

        // Then the final image of the reload replaces it
        #expect(recordedPreviews.count == 2)
        let cached = cache[Test.request]
        #expect(cached?.isPreview == false)
        #expect(cached?.image === response.image)
    }

    // MARK: Scale

#if os(iOS) || os(visionOS)
    @Test func overridingImageScaleWithFloat() async throws {
        // GIVEN
        let request = ImageRequest(url: Test.url).with { $0.scale = 7.0 }

        // WHEN/THEN
        dataLoader.servesFirstChunkAutomatically = false
        let task = pipeline.imageTask(with: request)
        let stream = task.previews
        dataLoader.resume()
        var previewScale: CGFloat?
        for try await preview in stream {
            previewScale = preview.image.scale
            dataLoader.resume()
        }
        _ = try await task.response

        #expect(previewScale == 7)
    }
#endif
}

/// Holds the processing of the first preview until `releasePreview()` is
/// called, and passes the other images through.
private final class PreviewHoldingProcessor: ImageProcessing, @unchecked Sendable {
    let identifier = "PreviewHoldingProcessor"
    let isHoldingPreview = AsyncGate()
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var isPreviewHeld = false

    func releasePreview() {
        release.signal()
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        image
    }

    func process(_ container: ImageContainer, context: ImageProcessingContext) throws -> ImageContainer {
        let isHeld = lock.withLock {
            defer { isPreviewHeld = isPreviewHeld || !context.isCompleted }
            return !context.isCompleted && !isPreviewHeld
        }
        if isHeld {
            isHoldingPreview.open()
            release.wait()
        }
        return container
    }
}
