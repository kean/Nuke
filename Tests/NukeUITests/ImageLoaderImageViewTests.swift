// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
@testable import Nuke
@testable import NukeUI

#if !os(watchOS)

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Covers what an image view displays when an ``ImageLoader`` loads into it.
@Suite(.timeLimit(.minutes(5))) @MainActor
struct ImageLoaderImageViewTests {
    let dataLoader: MockDataLoader
    let imageCache: MockImageCache
    let pipeline: ImagePipeline
    let imageView = _PlatformImageView()
    let placeholder = Test.image(named: "fixture-tiny", extension: "jpeg")
    let failureImage = Test.image(named: "fixture-tiny", extension: "jpeg")

    init() {
        let dataLoader = MockDataLoader()
        let imageCache = MockImageCache()
        self.dataLoader = dataLoader
        self.imageCache = imageCache
        self.pipeline = ImagePipeline {
            $0.dataLoader = dataLoader
            $0.imageCache = imageCache
            $0.dataCache = MockDataCache()
        }
    }

    @Test func memoryCacheHitIsDisplayedSynchronously() {
        // Given
        let container = Test.container
        imageCache[Test.request] = container

        // When
        ImageLoader.load(Test.request, into: imageView, pipeline: pipeline)

        // Then
        #expect(imageView.image === container.image)
    }

    @Test func loadedImageIsDisplayed() async throws {
        // When
        let response = try await ImageLoader.load(Test.request, into: imageView, pipeline: pipeline).response

        // Then
        #expect(imageView.image === response.image)
    }

    @Test func placeholderIsDisplayedWhileLoading() async throws {
        // Given
        dataLoader.isSuspended = true

        // When
        let handle = ImageLoader.load(Test.request, into: imageView, presentation: .init(placeholder: placeholder), pipeline: pipeline)

        // Then
        #expect(imageView.image === placeholder)

        // When the image arrives
        dataLoader.isSuspended = false
        let response = try await handle.response

        // Then it replaces the placeholder
        #expect(imageView.image === response.image)
    }

    /// A cell configured again for the image it's loading keeps the task, and
    /// its owner can have cleared the image view in `prepareForReuse`.
    @Test func loadingTheSameImageAgainDisplaysTheNewPlaceholder() async throws {
        // Given
        dataLoader.isSuspended = true
        let first = ImageLoader.load(Test.request, into: imageView, presentation: .init(placeholder: placeholder), pipeline: pipeline)

        // When
        imageView.image = nil
        let otherPlaceholder = Test.rgbImage(width: 8, height: 8)
        let second = ImageLoader.load(Test.request, into: imageView, presentation: .init(placeholder: otherPlaceholder))

        // Then the task keeps running, and the view displays the new placeholder
        #expect(second.task === first.task)
        #expect(imageView.image === otherPlaceholder)

        // When the image arrives
        dataLoader.isSuspended = false
        let response = try await second.response

        // Then it replaces the placeholder
        #expect(imageView.image === response.image)
        #expect(dataLoader.createdTaskCount == 1)
    }

    @Test func previousImageIsClearedWhenNewLoadStarts() async throws {
        // Given
        _ = try await ImageLoader.load(Test.request, into: imageView, pipeline: pipeline).response
        #expect(imageView.image != nil)

        // When
        dataLoader.isSuspended = true
        ImageLoader.load(URL(string: "https://example.com/other.jpg")!, into: imageView)

        // Then
        #expect(imageView.image == nil)
    }

    @Test func previousImageIsKeptWhenLoaderKeepsIt() async throws {
        // Given
        let response = try await ImageLoader.load(Test.request, into: imageView, pipeline: pipeline).response
        ImageLoader.loader(for: imageView).keepsPreviousImage = true

        // When
        dataLoader.isSuspended = true
        ImageLoader.load(URL(string: "https://example.com/other.jpg")!, into: imageView, presentation: .init(placeholder: placeholder))

        // Then
        #expect(imageView.image === response.image)
    }

    @Test func failureImageIsDisplayedOnFailure() async {
        // Given
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))

        // When
        let result = await ImageLoader.load(Test.request, into: imageView, presentation: .init(placeholder: placeholder, failureImage: failureImage), pipeline: pipeline).result

        // Then
        #expect(result.error != nil)
        #expect(imageView.image === failureImage)
    }

    @Test func placeholderIsKeptOnFailureWithoutFailureImage() async {
        // Given
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))

        // When
        _ = await ImageLoader.load(Test.request, into: imageView, presentation: .init(placeholder: placeholder), pipeline: pipeline).result

        // Then
        #expect(imageView.image === placeholder)
    }

    @Test func nilRequestDisplaysTheFailureImage() {
        // When
        ImageLoader.load(nil as URL?, into: imageView, presentation: .init(failureImage: failureImage), pipeline: pipeline)

        // Then
        #expect(imageView.image === failureImage)
    }

    @Test func customTransitionRunsForLoadedImages() async throws {
        // Given
        var displayed: [PlatformImage] = []
        let presentation = ImageLoader.Presentation(transition: .custom { imageView, container in
            imageView.image = container.image
            displayed.append(container.image)
        })

        // When
        let response = try await ImageLoader.load(Test.request, into: imageView, presentation: presentation, pipeline: pipeline).response

        // Then
        #expect(displayed.count == 1)
        #expect(displayed.first === response.image)
    }

    @Test func customTransitionDoesNotRunForMemoryCacheHit() {
        // Given
        let container = Test.container
        imageCache[Test.request] = container
        var transitionCount = 0
        let presentation = ImageLoader.Presentation(transition: .custom { _, _ in
            transitionCount += 1
        })

        // When
        ImageLoader.load(Test.request, into: imageView, presentation: presentation, pipeline: pipeline)

        // Then
        #expect(transitionCount == 0)
        #expect(imageView.image === container.image)
    }

    /// The fade cross-dissolves from what the view displays. Fading in from
    /// transparent would blink an image that is already on screen, such as a
    /// preview the final image replaces.
    @Test func fadeInDoesNotStartFromTransparent() async throws {
        // Given a preview on screen
#if os(macOS)
        imageView.wantsLayer = true
#endif
        imageCache[Test.request] = ImageContainer(image: Test.image, isPreview: true)
        let presentation = ImageLoader.Presentation(transition: .fadeIn(duration: 0.33))
        var animations: [CAAnimation] = []
        let handle = ImageLoader.load(Test.request, into: imageView, pipeline: pipeline) { imageView, state in
            presentation.render(state, in: imageView)
            if case .finished = state.event {
                animations = Self.animations(of: imageView)
            }
        }
        #expect(imageView.image != nil)

        // When the final image replaces it
        let response = try await handle.response

        // Then
        #expect(imageView.image === response.image)
        let fadesFromTransparent = animations.contains {
            guard let animation = $0 as? CABasicAnimation, animation.keyPath == "opacity" else { return false }
            return (animation.fromValue as? NSNumber)?.floatValue == 0
        }
        #expect(!fadesFromTransparent)
#if os(macOS)
        #expect(animations.contains { ($0 as? CATransition)?.type == .fade })
#endif
    }

    private static func animations(of imageView: _PlatformImageView) -> [CAAnimation] {
#if os(macOS)
        guard let layer = imageView.layer else { return [] }
#else
        let layer = imageView.layer
#endif
        return (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) }
    }

    // MARK: - Rendering From a Closure

    @Test func presentationRendersFromAClosure() async throws {
        // Given
        dataLoader.isSuspended = true
        let presentation = ImageLoader.Presentation(placeholder: placeholder)
        var renderCount = 0

        // When
        let handle = ImageLoader.load(Test.request, into: imageView, pipeline: pipeline) { imageView, state in
            presentation.render(state, in: imageView)
            renderCount += 1
        }

        // Then
        #expect(renderCount == 1)
        #expect(imageView.image === placeholder)

        // When the image arrives
        dataLoader.isSuspended = false
        let response = try await handle.response

        // Then it replaces the placeholder
        #expect(imageView.image === response.image)
    }

    @Test func presentationRendersTheFailureImageFromAClosure() async {
        // Given
        dataLoader.results[Test.url] = .failure(NSError(domain: "test", code: 42))
        let presentation = ImageLoader.Presentation(placeholder: placeholder, failureImage: failureImage)

        // When
        _ = await ImageLoader.load(Test.request, into: imageView, pipeline: pipeline) { imageView, state in
            presentation.render(state, in: imageView)
        }.result

        // Then
        #expect(imageView.image === failureImage)
    }

#if !os(macOS)
    @Test func contentModeChangesAlongWithThePresentation() async throws {
        // Given
        dataLoader.isSuspended = true
        let presentation = ImageLoader.Presentation(placeholder: placeholder)

        // When
        let handle = ImageLoader.load(Test.request, into: imageView, pipeline: pipeline) { imageView, state in
            presentation.render(state, in: imageView)
            imageView.contentMode = state.image == nil ? .center : .scaleAspectFill
        }

        // Then
        #expect(imageView.image === placeholder)
        #expect(imageView.contentMode == .center)

        // When the image arrives
        dataLoader.isSuspended = false
        let response = try await handle.response

        // Then
        #expect(imageView.image === response.image)
        #expect(imageView.contentMode == .scaleAspectFill)
    }
#endif

    @Test func presentationRendersACreatedState() {
        // Given
        let presentation = ImageLoader.Presentation(placeholder: placeholder, failureImage: failureImage)
        let error = ImagePipeline.Error.imageRequestMissing

        // When
        presentation.render(ImageLoader.State(event: .started(nil), isLoading: true), in: imageView)

        // Then
        #expect(imageView.image === placeholder)

        // When
        presentation.render(ImageLoader.State(event: .finished(.failure(error), isSynchronous: true), result: .failure(error)), in: imageView)

        // Then
        #expect(imageView.image === failureImage)
    }

    @Test func resetClearsTheImageView() {
        // Given
        imageCache[Test.request] = Test.container
        ImageLoader.load(Test.request, into: imageView, pipeline: pipeline)

        // When
        ImageLoader.loader(for: imageView).reset()

        // Then
        #expect(imageView.image == nil)
    }
}

#endif
