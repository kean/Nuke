// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
@testable import Nuke

@Suite(.timeLimit(.minutes(5))) @ImagePipelineActor
struct TaskTests {
    // MARK: - Starter

    @Test func starterCalledOnFirstSubscription() {
        // Given
        var startCount = 0
        _ = SimpleTask<Int, Error>(starter: { _ in
            startCount += 1
        })

        // Then
        #expect(startCount == 0)
    }

    @Test func starterCalledWhenSubscriptionIsAdded() {
        // Given
        var startCount = 0
        let task = SimpleTask<Int, Error>(starter: { _ in
            startCount += 1
        })

        // When first subscription is added
        _ = task.subscribe { _ in }

        // Then started is called
        #expect(startCount == 1)
    }

    @Test func starterOnlyCalledOnce() {
        // Given
        var startCount = 0
        let task = SimpleTask<Int, Error>(starter: { _ in
            startCount += 1
        })

        // When two subscriptions are added
        _ = task.subscribe { _ in }
        _ = task.subscribe { _ in }

        // Then started is only called once
        #expect(startCount == 1)
    }

    @Test func starterIsDeallocated() {
        // Given
        class Foo {
        }

        weak var weakFoo: Foo?

        let task: AsyncTask<Int, Error> = autoreleasepool { // Just in case
            let foo = Foo()
            weakFoo = foo
            return SimpleTask<Int, Error>(starter: { _ in
                _ = foo // Retain foo
            })
        }

        #expect(weakFoo != nil, "Foo is retained by starter")

        // When first subscription is added and starter is called
        _ = task.subscribe { _ in }

        // Then
        #expect(weakFoo == nil, "Started wasn't deallocated")
    }

    // MARK: - Subscribe

    @Test func whenSubscriptionAddedEventsAreForwarded() {
        // Given
        let task = SimpleTask<Int, MyError>(starter: {
            $0.send(progress: TaskProgress(completed: 1, total: 2))
            $0.send(value: 1)
            $0.send(progress: TaskProgress(completed: 2, total: 2))
            $0.send(value: 2, isCompleted: true)
        })

        // When
        var recordedEvents = [AsyncTask<Int, MyError>.Event]()
        _ = task.subscribe { event in
            recordedEvents.append(event)
        }

        // Then
        #expect(recordedEvents == [
            .progress(TaskProgress(completed: 1, total: 2)),
            .value(1, isCompleted: false),
            .progress(TaskProgress(completed: 2, total: 2)),
            .value(2, isCompleted: true)
        ])
    }

    @Test func bothSubscriptionsReceiveEvents() {
        // Given
        let task = AsyncTask<Int, MyError>()

        // When there are two subscriptions
        var eventCount = 0

        _ = task.subscribe { event in
            #expect(event == .value(1, isCompleted: false))
            eventCount += 1 }
        _ = task.subscribe { event in
            #expect(event == .value(1, isCompleted: false))
            eventCount += 1
        }

        task.send(value: 1)

        // Then
        #expect(eventCount == 2)
    }

    @Test func cantSubscribeToAlreadyCancelledTask() async {
        // Given
        let task = SimpleTask<Int, MyError>(starter: { _ in })
        let subscription = task.subscribe { _ in }

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        let subscriptionWasRejected = task.subscribe { _ in }.isNil
        #expect(subscriptionWasRejected)
    }

    @Test func cantSubscribeToAlreadySucceededTask() {
        // Given
        let task = AsyncTask<Int, MyError>()
        _ = task.subscribe { _ in }

        // When
        task.send(value: 1, isCompleted: true)

        // Then
        let subscriptionWasRejected = task.subscribe { _ in }.isNil
        #expect(subscriptionWasRejected)
    }

    @Test func cantSubscribeToAlreadyFailedTasks() {
        // Given
        let task = AsyncTask<Int, MyError>()
        _ = task.subscribe { _ in }

        // When
        task.send(error: .init(raw: "1"))

        // Then
        let subscriptionWasRejected = task.subscribe { _ in }.isNil
        #expect(subscriptionWasRejected)
    }

    @Test func subscribeToTaskWithSynchronousCompletionReturnsNil() async {
        // Given
        let task = SimpleTask<Int, MyError> { (task) in
            task.send(value: 0, isCompleted: true)
        }

        // When
        await confirmation { confirm in
            let subscription = task.subscribe { _ in
                confirm()
            }

            // Then
            let subscriptionWasRejected = subscription.isNil
            #expect(subscriptionWasRejected)
        }
    }

    // MARK: - Subscribers

    @Test func containsImageTaskVisitsEverySubscriber() {
        // Given a task with no subscribers
        let pipeline = ImagePipeline()
        let imageTask = ImageTask(taskID: 1, request: ImageRequest(url: Test.url), isDataTask: false, pipeline: pipeline, onEvent: nil)
        let task = SimpleTask<Int, MyError>()
        #expect(!task.containsImageTask { _ in true })

        // When the first subscriber isn't an image task
        _ = task.subscribe { _ in }
        #expect(!task.containsImageTask { _ in true })

        // When an image task is subscribed through another task
        let child = SimpleTask<Int, MyError>()
        _ = task.publisher.subscribe(child) { _, _ in }
        _ = child.publisher.subscribe(subscriber: imageTask) { _ in }

        // Then the walk finds it past the first subscriber
        #expect(task.containsImageTask { $0 === imageTask })
        #expect(!task.containsImageTask { $0 !== imageTask })
    }

    // MARK: - Unsubscribe

    @Test func whenSubscriptionIsRemovedNoEventsAreSent() async {
        // Given
        let task = AsyncTask<Int, MyError>()
        var recordedEvents = [AsyncTask<Int, MyError>.Event]()
        let subscription = task.subscribe { recordedEvents.append($0) }

        // When
        subscription?.unsubscribe()
        await Task.yield()
        task.send(value: 1)

        // Then
        #expect(recordedEvents.isEmpty, "Expect no events to be received by observer after subscription is removed")
    }

    @Test func whenSubscriptionIsRemovedTaskBecomesDisposed() async {
        // Given
        let task = AsyncTask<Int, MyError>()
        let subscription = task.subscribe { _ in }

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        #expect(task.isDisposed, "Expect task to be marked as disposed")
    }

    @Test func whenSubscriptionIsRemovedOnCancelIsCalled() async {
        // Given
        let task = AsyncTask<Int, MyError>()
        let subscription = task.subscribe { _ in }

        var onCancelledIsCalled = false
        task.onCancelled = {
            onCancelledIsCalled = true
        }

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        #expect(onCancelledIsCalled)
    }

    @Test func whenSubscriptionIsRemovedOperationIsCancelled() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription = task.subscribe { _ in }
        #expect(!operation.isCancelled)

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        #expect(operation.isCancelled)
    }

    @Test func whenSubscriptionIsRemovedDependencyIsCancelled() async {
        // Given
        let operation = TaskQueue.Operation()
        let dependency = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let task = SimpleTask<Int, MyError>(starter: { $0.dependency = dependency.subscribe { _ in } })
        var subscription = task.subscribe { _ in }
        #expect(!operation.isCancelled)

        // When
        await waitForCancellation(of: operation) {
            subscription.take()?.unsubscribe()
        }

        // Then
        #expect(operation.isCancelled)
    }

    @Test func whenOneOfTwoSubscriptionsAreRemovedTaskNotCancelled() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription1 = task.subscribe { _ in }
        _ = task.subscribe { _ in }

        // When
        subscription1?.unsubscribe()
        await Task.yield()

        // Then
        #expect(!operation.isCancelled)
    }

    @Test func whenTwoOfTwoSubscriptionsAreRemovedTaskIsCancelled() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription1 = task.subscribe { _ in }
        let subscription2 = task.subscribe { _ in }

        // When
        subscription1?.unsubscribe()
        subscription2?.unsubscribe()
        await Task.yield()

        // Then
        #expect(operation.isCancelled)
    }

    // MARK: - Priority

    @Test func whenPriorityIsUpdatedOperationPriorityAlsoUpdated() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription = task.subscribe { _ in }

        // When
        subscription?.setPriority(.high)
        await Task.yield()

        // Then
        #expect(operation.priority == .high)
    }

    @Test func whenTaskChangesOperationPriorityUpdated() async {
        // Given
        let task = AsyncTask<Int, MyError>()
        let subscription = task.subscribe { _ in }

        // When
        subscription?.setPriority(.high)
        await Task.yield()
        let operation = TaskQueue.Operation()
        task.operation = operation

        // Then
        #expect(operation.priority == .high)
    }

    @Test func thatPriorityCanBeLowered() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription = task.subscribe { _ in }

        // When
        subscription?.setPriority(.low)
        await Task.yield()

        // Then
        #expect(operation.priority == .low)
    }

    @Test func thatPriorityEqualMaximumPriorityOfAllSubscriptions() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription1 = task.subscribe { _ in }
        let subscription2 = task.subscribe { _ in }

        // When
        subscription1?.setPriority(.low)
        subscription2?.setPriority(.high)
        await Task.yield()

        // Then
        #expect(operation.priority == .high)
    }

    @Test func whenSubscriptionIsRemovedPriorityIsUpdated() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription1 = task.subscribe { _ in }
        let subscription2 = task.subscribe { _ in }

        subscription1?.setPriority(.low)
        subscription2?.setPriority(.high)
        await Task.yield()

        // When
        subscription2?.unsubscribe()
        await Task.yield()

        // Then
        #expect(operation.priority == .low)
    }

    @Test func whenSubscriptionLowersPriorityButExistingSubscriptionHasHigherPriority() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription1 = task.subscribe { _ in }
        let subscription2 = task.subscribe { _ in }

        // When
        subscription2?.setPriority(.high)
        subscription1?.setPriority(.low)
        await Task.yield()

        // Then order of updating sub
        #expect(operation.priority == .high)
    }

    @Test func subscribingWithHigherPriorityRaisesTaskPriority() {
        // Given
        let operation = TaskQueue.Operation()
        let dependencyOperation = TaskQueue.Operation()
        let dependency = SimpleTask<Int, MyError>(starter: { $0.operation = dependencyOperation })
        let task = SimpleTask<Int, MyError>(starter: {
            $0.operation = operation
            $0.dependency = dependency.subscribe { _ in }
        })
        _ = task.subscribe(priority: .low) { _ in }
        #expect(task.priority == .low)

        // When another subscriber joins with a higher priority
        _ = task.subscribe(priority: .veryHigh) { _ in }

        // Then the task, its operation, and its dependency all follow it
        #expect(task.priority == .veryHigh)
        #expect(operation.priority == .veryHigh)
        #expect(dependency.priority == .veryHigh)
        #expect(dependencyOperation.priority == .veryHigh)
    }

    /// The first subscription is stored separately from the rest, so when it's
    /// removed, the priority has to come from the rest alone.
    @Test func whenFirstSubscriptionIsRemovedPriorityComesFromTheRest() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let first = task.subscribe(priority: .veryHigh) { _ in }
        _ = task.subscribe(priority: .low) { _ in }
        _ = task.subscribe(priority: .high) { _ in }
        #expect(operation.priority == .veryHigh)

        // When
        first?.unsubscribe()
        await Task.yield()

        // Then it's the highest of the rest – not `.normal`, which is also
        // what a task without any subscriptions falls back to
        #expect(task.priority == .high)
        #expect(operation.priority == .high)
        #expect(!operation.isCancelled)
    }

    @Test func subscriptionsAddedAfterTheFirstIsRemovedKeepTheTaskAlive() async {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let first = task.subscribe { _ in }

        // When the first subscriber leaves after another one joins, and then
        // a third one joins
        let second = task.subscribe { _ in }
        first?.unsubscribe()
        var received = [AsyncTask<Int, MyError>.Event]()
        let third = task.subscribe { received.append($0) }
        second?.unsubscribe()
        await Task.yield()

        // Then the task keeps running for the remaining subscriber
        let isSubscribed = !third.isNil
        #expect(isSubscribed)
        #expect(!task.isDisposed)
        #expect(!operation.isCancelled)
        task.send(value: 1, isCompleted: true)
        #expect(received == [.value(1, isCompleted: true)])
    }

    @Test func settingPriorityAfterTheTaskCompletedIsIgnored() {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let subscription = task.subscribe { _ in }
        task.send(value: 1, isCompleted: true)

        // When
        subscription?.setPriority(.veryHigh)

        // Then
        #expect(task.priority == .normal)
        #expect(operation.priority == .normal)
    }

    @Test func priorityOfDependencyUpdated() async {
        // Given
        let operation = TaskQueue.Operation()
        let dependency = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        let task = SimpleTask<Int, MyError>(starter: { $0.dependency = dependency.subscribe { _ in } })
        let subscription = task.subscribe { _ in }

        // When
        await waitForPriorityChange(of: operation, to: .high) {
            subscription?.setPriority(.high)
        }

        // Then
        #expect(operation.priority == .high)
    }

    // MARK: - Dispose

    @Test func executingTaskIsntDisposed() {
        // Given
        let task = AsyncTask<Int, MyError>()
        var isDisposeCalled = false
        task.onDisposed = { isDisposeCalled = true }
        _ = task.subscribe { _ in }

        // When
        task.send(value: 1) // Casually sending value

        // Then
        #expect(!isDisposeCalled)
        #expect(!task.isDisposed)
    }

    @Test func thatTaskIsDisposedWhenCancelled() async {
        // Given
        let task = SimpleTask<Int, MyError>(starter: { _ in })
        var isDisposeCalled = false
        task.onDisposed = { isDisposeCalled = true }
        let subscription = task.subscribe { _ in }

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        #expect(isDisposeCalled)
        #expect(task.isDisposed)
    }

    @Test func thatTaskIsDisposedWhenCompletedWithSuccess() {
        // Given
        let task = AsyncTask<Int, MyError>()
        var isDisposeCalled = false
        task.onDisposed = { isDisposeCalled = true }
        _ = task.subscribe { _ in }

        // When
        task.send(value: 1, isCompleted: true)

        // Then
        #expect(isDisposeCalled)
        #expect(task.isDisposed)
    }

    @Test func thatTaskIsDisposedWhenCompletedWithFailure() {
        // Given
        let task = AsyncTask<Int, MyError>()
        var isDisposeCalled = false
        task.onDisposed = { isDisposeCalled = true }
        _ = task.subscribe { _ in }

        // When
        task.send(error: .init(raw: "1"))

        // Then
        #expect(isDisposeCalled)
        #expect(task.isDisposed)
    }

    @Test func whenDependencyFailsOutstandingOperationIsCancelled() {
        // Given a task waiting on an operation and on a dependency
        let operation = TaskQueue.Operation()
        let dependency = SimpleTask<Int, MyError>()
        let task = SimpleTask<Int, MyError>(starter: {
            $0.operation = operation
            $0.dependency = dependency.publisher.subscribe($0) { _, _ in }
        })
        _ = task.subscribe { _ in }
        #expect(!operation.isCancelled)

        // When the dependency fails
        dependency.send(error: .init(raw: "1"))

        // Then the orphaned operation isn't left to occupy a queue slot
        #expect(operation.isCancelled)
    }

    @Test func whenTaskFailsItsOwnOperationIsNotCancelled() {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        _ = task.subscribe { _ in }

        // When the task reports the error itself, which it does from inside
        // the operation that runs it
        task.send(error: .init(raw: "1"))

        // Then
        #expect(!operation.isCancelled)
    }

    @Test func whenTaskCompletesWithSuccessOperationIsNotCancelled() {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        _ = task.subscribe { _ in }

        // When
        task.send(value: 1, isCompleted: true)

        // Then
        #expect(!operation.isCancelled)
    }

    @Test func whenTaskSendsIntermediateValueOperationIsNotCancelled() {
        // Given
        let operation = TaskQueue.Operation()
        let task = SimpleTask<Int, MyError>(starter: { $0.operation = operation })
        _ = task.subscribe { _ in }

        // When
        task.send(value: 1)

        // Then
        #expect(!operation.isCancelled)
    }

    /// The pipeline drops the subscription of a finished image task instead
    /// of unsubscribing, but an unsubscribe that arrives after the completion
    /// must not be mistaken for a cancellation either.
    @Test func unsubscribingFromCompletedTaskDoesNotCancelIt() async {
        // Given
        let operation = TaskQueue.Operation()
        let dependencyOperation = TaskQueue.Operation()
        let dependency = SimpleTask<Int, MyError>(starter: { $0.operation = dependencyOperation })
        let task = SimpleTask<Int, MyError>(starter: {
            $0.operation = operation
            $0.dependency = dependency.subscribe { _ in }
        })
        var disposeCount = 0
        var isCancelledCalled = false
        task.onDisposed = { disposeCount += 1 }
        task.onCancelled = { isCancelledCalled = true }
        let subscription = task.subscribe { _ in }
        task.send(value: 1, isCompleted: true)

        // When
        subscription?.unsubscribe()
        await Task.yield()

        // Then
        #expect(disposeCount == 1)
        #expect(!isCancelledCalled)
        #expect(!operation.isCancelled)
        #expect(!dependencyOperation.isCancelled)
    }

    @Test func eventsSentAfterCompletionAreDropped() {
        // Given
        let task = AsyncTask<Int, MyError>()
        var received = [AsyncTask<Int, MyError>.Event]()
        _ = task.subscribe { received.append($0) }
        task.send(value: 1, isCompleted: true)

        // When
        task.send(progress: TaskProgress(completed: 1, total: 1))
        task.send(value: 2)
        task.send(value: 3, isCompleted: true)
        task.send(error: .init(raw: "late"))

        // Then
        #expect(received == [.value(1, isCompleted: true)])
    }

    @Test func eventsSentAfterFailureAreDropped() {
        // Given
        let task = AsyncTask<Int, MyError>()
        var received = [AsyncTask<Int, MyError>.Event]()
        _ = task.subscribe { received.append($0) }
        task.send(error: .init(raw: "1"))

        // When
        task.send(value: 1, isCompleted: true)
        task.send(error: .init(raw: "2"))

        // Then
        #expect(received == [.error(.init(raw: "1"))])
    }

    /// A dependent task that finishes first lets go of its dependency, which
    /// keeps running. The two would otherwise hold each other until the
    /// dependency finished: forever if it never does.
    @Test func dependentTaskThatFinishesFirstLetsGoOfItsDependency() {
        // Given
        weak var weakDependency: AsyncTask<Int, MyError>?
        weak var weakDependent: SimpleTask<Int, MyError>?
        do {
            let dependency = AsyncTask<Int, MyError>()
            let dependent = SimpleTask<Int, MyError>()
            weakDependency = dependency
            weakDependent = dependent
            dependent.dependency = dependency.publisher.subscribe(dependent) { _, _ in }

            // When
            dependent.send(value: 0, isCompleted: true)

            // Then the dependency keeps running
            #expect(!dependency.isDisposed)
        }

        // Then neither is held once nothing else holds the dependency
        #expect(weakDependency == nil)
        #expect(weakDependent == nil)
    }

    /// A finished task that dropped its subscription without unsubscribing
    /// is held until the last event of its dependency, and must not be sent
    /// any events in the meantime.
    @Test func finishedDependentTaskIsSkippedAndReleased() {
        // Given a dependency with a finished dependent task and another subscriber
        let dependency = AsyncTask<Int, MyError>()
        var values: [Int] = []
        weak var weakDependent: SimpleTask<Int, MyError>?
        do {
            let dependent = SimpleTask<Int, MyError>()
            weakDependent = dependent
            _ = dependency.publisher.subscribe(dependent) { value, _ in values.append(value) }
            dependent.send(value: 0, isCompleted: true)
        }
        var received = [AsyncTask<Int, MyError>.Event]()
        _ = dependency.subscribe { received.append($0) }
        #expect(weakDependent != nil)

        // When
        dependency.send(progress: TaskProgress(completed: 1, total: 2))
        dependency.send(value: 1, isCompleted: true)

        // Then the remaining subscriber gets the events, the finished task
        // gets none, and the dependency lets go of it
        #expect(values.isEmpty)
        #expect(received == [
            .progress(TaskProgress(completed: 1, total: 2)),
            .value(1, isCompleted: true)
        ])
        #expect(weakDependent == nil)
    }

    /// A subscriber that doesn't unsubscribe is held until the last event, and
    /// one that unsubscribes is let go of right away.
    @Test func subscribersAreReleasedWithTheLastEventOrOnUnsubscribe() {
        // Given a task with two subscribers
        let task = AsyncTask<Int, MyError>()
        weak var weakStaying: SimpleTask<Int, MyError>?
        weak var weakLeaving: SimpleTask<Int, MyError>?
        var leaving: TaskSubscription?
        do {
            let staying = SimpleTask<Int, MyError>()
            let leavingTask = SimpleTask<Int, MyError>()
            weakStaying = staying
            weakLeaving = leavingTask
            _ = task.publisher.subscribe(staying) { _, _ in }
            leaving = task.publisher.subscribe(leavingTask) { _, _ in }
        }
        #expect(weakStaying != nil)
        #expect(weakLeaving != nil)

        // When one unsubscribes
        leaving.take()?.unsubscribe()

        // Then it is released, and the other one is held
        #expect(weakLeaving == nil)
        #expect(weakStaying != nil)

        // When the task finishes
        task.send(value: 1, isCompleted: true)

        // Then the other one is released too
        #expect(weakStaying == nil)
    }

    // MARK: - TaskPool

    @Test func poolReturnsTheOutstandingTaskForTheSameKey() throws {
        // Given
        let pool = TaskPool<String, Int, MyError>(true)
        var created: [AsyncTask<Int, MyError>] = []
        func publisher(for key: String) -> AsyncTask<Int, MyError>.Publisher {
            pool.publisherForKey(key) {
                let task = AsyncTask<Int, MyError>()
                created.append(task)
                return task
            }
        }

        // When
        var received: [Int] = []
        _ = publisher(for: "a").subscribe(subscriber: Observer.shared) { if case .value(let value, _) = $0 { received.append(value) } }
        _ = publisher(for: "a").subscribe(subscriber: Observer.shared) { if case .value(let value, _) = $0 { received.append(value) } }
        _ = publisher(for: "b").subscribe(subscriber: Observer.shared) { _ in }

        // Then both subscribers of "a" share one task
        try #require(created.count == 2)
        created[0].send(value: 1, isCompleted: true)
        #expect(received == [1, 1])
    }

    @Test func poolCreatesNewTaskOnceTheOutstandingOneIsDisposed() async throws {
        // Given
        let pool = TaskPool<String, Int, MyError>(true)
        var created: [AsyncTask<Int, MyError>] = []
        func publisher() -> AsyncTask<Int, MyError>.Publisher {
            pool.publisherForKey("a") {
                let task = AsyncTask<Int, MyError>()
                created.append(task)
                return task
            }
        }

        // When the first task completes
        _ = publisher().subscribe(subscriber: Observer.shared) { _ in }
        created[0].send(value: 1, isCompleted: true)

        // And the one that replaces it is cancelled
        let subscription = publisher().subscribe(subscriber: Observer.shared) { _ in }
        #expect(created.count == 2)
        subscription?.unsubscribe()
        await Task.yield()
        _ = publisher().subscribe(subscriber: Observer.shared) { _ in }

        // Then each of them is replaced instead of being reused
        try #require(created.count == 3)
        #expect(created[0].isDisposed)
        #expect(created[1].isDisposed)
        #expect(!created[2].isDisposed)
    }

    /// A subscriber can ask for the same work from its completion handler – to
    /// retry a failure, say. The task that is finishing has to be out of the
    /// pool by then, or the subscriber would join it instead of getting the
    /// work done again.
    @Test(arguments: [false, true])
    func taskIsDisposedBeforeSubscribersGetTheCompletion(isFailure: Bool) throws {
        // Given a subscriber that asks for the same work once the task is done
        let pool = TaskPool<String, Int, MyError>(true)
        var created: [AsyncTask<Int, MyError>] = []
        func publisher() -> AsyncTask<Int, MyError>.Publisher {
            pool.publisherForKey("a") {
                let task = AsyncTask<Int, MyError>()
                created.append(task)
                return task
            }
        }
        var isDisposedWhenCompleted: Bool?
        var received = [AsyncTask<Int, MyError>.Event]()
        _ = publisher().subscribe(subscriber: Observer.shared) { _ in
            isDisposedWhenCompleted = created[0].isDisposed
            _ = publisher().subscribe(subscriber: Observer.shared) { received.append($0) }
        }

        // When
        if isFailure {
            created[0].send(error: .init(raw: "1"))
        } else {
            created[0].send(value: 1, isCompleted: true)
        }

        // Then it gets a new task, which does the work again
        #expect(isDisposedWhenCompleted == true)
        try #require(created.count == 2)
        created[1].send(value: 2, isCompleted: true)
        #expect(received == [.value(2, isCompleted: true)])
    }

    @Test func poolWithCoalescingDisabledNeitherSharesTasksNorComputesKeys() {
        // Given
        let pool = TaskPool<String, Int, MyError>(false)
        var keyCount = 0
        func makeKey() -> String {
            keyCount += 1
            return "a"
        }

        // When
        var createdCount = 0
        for _ in 0..<2 {
            _ = pool.publisherForKey(makeKey()) {
                createdCount += 1
                return AsyncTask<Int, MyError>()
            }
        }

        // Then
        #expect(createdCount == 2)
        #expect(keyCount == 0)
    }
}

// MARK: - Helpers

private struct MyError: Equatable {
    let raw: String
}

@ImagePipelineActor
private final class SimpleTask<T, E>: AsyncTask<T, E>, @unchecked Sendable {
    private var starter: ((SimpleTask) -> Void)?

    /// Initializes the task with the `starter`.
    /// - parameter starter: The closure which gets called as soon as the first
    /// subscription is added to the task. Only gets called once and is immediately
    /// deallocated after it is called.
    init(starter: ((SimpleTask) -> Void)? = nil) {
        self.starter = starter
    }

    override func start() {
        starter?(self)
        starter = nil
    }
}

/// A subscriber that isn't an image task, shared by the tests.
@ImagePipelineActor
private final class Observer: ImageTaskSubscribers {
    static let shared = Observer()

    func containsImageTask(where predicate: (ImageTask) -> Bool) -> Bool {
        false
    }
}

@ImagePipelineActor
extension AsyncTask {
    func subscribe(priority: TaskPriority = .normal, _ observer: @escaping (Event) -> Void) -> TaskSubscription? {
        publisher.subscribe(priority: priority, subscriber: Observer.shared, observer)
    }
}

extension Optional where Wrapped: ~Copyable {
    /// `#expect(subscription == nil)` needs `Equatable`, which a noncopyable
    /// subscription can't conform to.
    var isNil: Bool {
        switch self {
        case .none: true
        case .some: false
        }
    }
}
