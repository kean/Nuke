// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
@testable import Nuke

/// `MainQueueEventDelivery` delivers the events of the closure-based API and
/// of the seam that NukeUI loads through. The tests hold the main queue while
/// they send, which is what a busy main thread does to a fast download.
@Suite(.timeLimit(.minutes(5))) @MainActor
struct MainQueueEventDeliveryTests {
    private let task = ImageTask(taskID: 1, request: Test.request, isDataTask: false, pipeline: ImagePipeline(), onEvent: nil)
    private let preview = ImageResponse(container: ImageContainer(image: Test.image, isPreview: true), request: Test.request)
    private let response = ImageResponse(container: Test.container, request: Test.request)

    @Test func eventsThatWaitForTheMainQueueTogetherAreDeliveredInOrder() async {
        // Given
        let delivered = LockedArray<ImageTask.Event>()
        let finished = TestExpectation()
        let delivery = MainQueueEventDelivery { event, _ in
            delivered.append(event)
            if case .finished = event { finished.fulfill() }
        }

        // When the events arrive faster than the main queue takes them
        for completed: Int64 in 1...3 {
            delivery.send(.progress(progress(completed)), task: task)
        }
        delivery.send(.preview(preview), task: task)
        for completed: Int64 in 4...6 {
            delivery.send(.progress(progress(completed)), task: task)
        }
        delivery.send(.finished(.success(response)), task: task)
        #expect(delivered.values.isEmpty)
        await finished.wait()

        // Then the progress updates no one has seen are merged into the
        // last one, and nothing moves past a preview
        #expect(delivered.values == [
            .progress(progress(3)),
            .preview(preview),
            .progress(progress(6)),
            .finished(.success(response))
        ])
    }

    @Test func eventThatArrivesAfterTheEarlierOnesWereDeliveredGetsABlockOfItsOwn() async {
        // Given a progress update that was already delivered
        let delivered = LockedArray<ImageTask.Event>()
        let progressDelivered = TestExpectation()
        let finished = TestExpectation()
        let delivery = MainQueueEventDelivery { event, _ in
            delivered.append(event)
            if case .finished = event {
                finished.fulfill()
            } else {
                progressDelivered.fulfill()
            }
        }
        delivery.send(.progress(progress(1)), task: task)
        await progressDelivered.wait()

        // When
        delivery.send(.finished(.success(response)), task: task)
        await finished.wait()

        // Then
        #expect(delivered.values == [
            .progress(progress(1)),
            .finished(.success(response))
        ])
    }

    private func progress(_ completed: Int64) -> ImageTask.Progress {
        ImageTask.Progress(completed: completed, total: 10)
    }
}
