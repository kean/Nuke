// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

#if canImport(UIKit)
import UIKit
#endif

#if canImport(AppKit)
import AppKit
#endif

/// Downloads, decodes, processes, and caches images.
///
/// The pipeline is the central component of the framework. It orchestrates a
/// graph of tasks - fetching data, decoding, processing, and decompressing
/// images - while automatically coalescing duplicate work, respecting
/// priorities, and managing multiple cache layers.
///
/// ```swift
/// let image = try await ImagePipeline.shared.image(for: url)
/// ```
///
/// Use ``ImagePipeline/Configuration-swift.struct`` to customize behavior, or
/// ``ImagePipeline/shared`` to use the default pipeline.
@ImagePipelineActor
public final class ImagePipeline: Sendable {
    /// Returns the shared image pipeline.
    nonisolated public static var shared: ImagePipeline {
        get { _shared.withLock { $0 } }
        set { _shared.withLock { $0 = newValue } }
    }

    nonisolated private static let _shared = OSAllocatedUnfairLock(initialState: ImagePipeline(configuration: .withURLCache))

    /// The pipeline configuration.
    nonisolated public let configuration: Configuration

    /// Provides access to the underlying caching subsystems.
    nonisolated public var cache: ImagePipeline.Cache { .init(pipeline: self) }

    let delegate: any ImagePipeline.Delegate
    let isDefaultDelegate: Bool

    private let tasks = LinkedList<ImageTask>()

    private let tasksLoadData: TaskPool<TaskLoadImageKey, ImageResponse, Error>
    private let tasksLoadImage: TaskPool<TaskLoadImageKey, ImageResponse, Error>
    private let tasksFetchOriginalImage: TaskPool<TaskFetchOriginalImageKey, ImageResponse, Error>
    private let tasksFetchOriginalData: TaskPool<TaskFetchOriginalDataKey, (Data, URLResponse?), Error>

    private(set) var isInvalidated = false

    nonisolated private var nextTaskID: UInt64 {
        _nextTaskID.withLock { value in
            value += 1
            return value
        }
    }
    nonisolated private let _nextTaskID = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    /// Records the diagnostics. `nil` unless
    /// ``Configuration-swift.struct/isDiagnosticsEnabled`` or
    /// ``Configuration-swift.struct/isDiagnosticsLoggingEnabled`` is set, so a
    /// recording point costs one nil-check when they are off.
    nonisolated let recorder: Diagnostics.Recorder?
    nonisolated let id: UUID
    nonisolated(unsafe) var onTaskStarted: ((ImageTask) -> Void)? // Debug purposes

    /// The number of image tasks the pipeline currently retains. Debug purposes.
    var taskCount: Int { tasks.count }

    /// The image tasks the pipeline currently retains, oldest first. Debug purposes.
    var activeTasks: [ImageTask] { tasks.elements }

    nonisolated deinit {
        let id = self.id
        Task { @ImagePipelineActor in ResumableDataStorage.shared.unregister(id) }
    }

    /// Initializes the instance with the given configuration.
    ///
    /// - parameters:
    ///   - configuration: The pipeline configuration.
    ///   - delegate: Provides more ways to customize the pipeline behavior on per-request basis.
    nonisolated public init(
        configuration: Configuration = Configuration(),
        delegate: (any ImagePipeline.Delegate)? = nil
    ) {
        let id = UUID()
        self.id = id
        self.configuration = configuration
        self.delegate = delegate ?? ImagePipelineDefaultDelegate()
        self.isDefaultDelegate = delegate == nil
        (configuration.dataLoader as? DataLoader)?.prefersIncrementalDelivery = configuration.isProgressiveDecodingEnabled

        let isCoalescingEnabled = configuration.isTaskCoalescingEnabled
        self.tasksLoadData = TaskPool(isCoalescingEnabled)
        self.tasksLoadImage = TaskPool(isCoalescingEnabled)
        self.tasksFetchOriginalImage = TaskPool(isCoalescingEnabled)
        self.tasksFetchOriginalData = TaskPool(isCoalescingEnabled)
        let isRecording = configuration.isDiagnosticsEnabled || configuration.isDiagnosticsLoggingEnabled
        self.recorder = isRecording ? Diagnostics.Recorder(pipelineID: id, signpostLog: configuration.signpostLog, isLoggingEnabled: configuration.isDiagnosticsLoggingEnabled) : nil

        Task { @ImagePipelineActor in ResumableDataStorage.shared.register(id) }
    }

    /// A convenient way to initialize the pipeline with a closure.
    ///
    /// Example usage:
    ///
    /// ```swift
    /// ImagePipeline {
    ///     $0.dataCache = try? DataCache(name: "com.myapp.datacache")
    ///     $0.dataCachePolicy = .automatic
    /// }
    /// ```
    ///
    /// - parameters:
    ///   - delegate: Provides more ways to customize the pipeline behavior on per-request basis.
    ///   - configure: A closure to configure the pipeline.
    nonisolated public convenience init(delegate: (any ImagePipeline.Delegate)? = nil, _ configure: (inout ImagePipeline.Configuration) -> Void) {
        var configuration = ImagePipeline.Configuration()
        configure(&configuration)
        self.init(configuration: configuration, delegate: delegate)
    }

    /// Invalidates the pipeline and cancels all outstanding tasks. Any new
    /// requests will immediately fail with ``ImagePipeline/Error/pipelineInvalidated`` error.
    nonisolated public func invalidate() {
        Task { @ImagePipelineActor in
            guard !self.isInvalidated else { return }
            self.isInvalidated = true
            while let node = self.tasks.first {
                self.imageTaskCancelCalled(node.value)
            }
        }
    }

    // MARK: - Loading Images (Async/Await)

    /// Creates a task with the given URL.
    ///
    /// The task starts executing the moment it is created.
    nonisolated public func imageTask(with url: URL) -> ImageTask {
        makeStartedImageTask(with: ImageRequest(url: url))
    }

    /// Creates a task with the given request.
    ///
    /// The task starts executing the moment it is created.
    nonisolated public func imageTask(with request: ImageRequest) -> ImageTask {
        makeStartedImageTask(with: request)
    }

    /// Returns an image for the given URL.
    nonisolated public func image(for url: URL) async throws(ImagePipeline.Error) -> PlatformImage {
        try await image(for: ImageRequest(url: url))
    }

    /// Returns an image for the given request.
    nonisolated public func image(for request: ImageRequest) async throws(ImagePipeline.Error) -> PlatformImage {
        try await imageTask(with: request).image
    }

    // MARK: - Loading Data (Async/Await)

    /// Returns image data for the given request.
    ///
    /// - parameter request: An image request.
    nonisolated public func data(for request: ImageRequest) async throws(ImagePipeline.Error) -> (Data, URLResponse?) {
        let task = makeStartedImageTask(with: request, isDataTask: true)
        let response = try await task.response
        return (response.container.data ?? Data(), response.urlResponse)
    }

    // MARK: - Loading Images (Callbacks)

    /// Creates a task with the given request, and calls `onEvent` with its
    /// events on the main queue. The task starts executing the moment it is
    /// created.
    ///
    /// Unlike the closure-based `loadImage(with:completion:)`, it also
    /// delivers the `finished` event of a cancelled task. Unlike
    /// `ImageTask/events`, it doesn't need a stream and a Swift task to read
    /// the events, which adds up in the UI code that starts a load per cell.
    nonisolated package func imageTask(
        with request: ImageRequest,
        onEvent: @escaping @MainActor @Sendable (ImageTask.Event, ImageTask) -> Void
    ) -> ImageTask {
        makeStartedImageTask(with: request) { event, task in
            let work: @MainActor @Sendable () -> Void = {
                onEvent(event, task)
            }
            DispatchQueue.main.async(execute: work)
        }
    }

    // MARK: - ImageTask (Internal)

    nonisolated func makeStartedImageTask(with request: ImageRequest, isDataTask: Bool = false, isPrefetch: Bool = false, onEvent: (@Sendable (ImageTask.Event, ImageTask) -> Void)? = nil) -> ImageTask {
        // The creation time is the one thing the diagnostics read off the actor.
        let task = ImageTask(taskID: nextTaskID, request: request, isDataTask: isDataTask, isPrefetch: isPrefetch, pipeline: self, onEvent: onEvent, createdAt: recorder?.now)
        // Important to call it before `imageTaskStartCalled`
        imageTaskCreated(task, isDataTask: isDataTask)
        task._task = Task { @ImagePipelineActor in
            await withUnsafeContinuation { continuation in
                task._continuation = continuation
                self.startImageTask(task, isDataTask: isDataTask)
            }
        }
        return task
    }

    // By this time, the task has `continuation` set and is fully wired.
    private func startImageTask(_ task: ImageTask, isDataTask: Bool) {
        // Stamped before the record is built: building it reads the request,
        // and that cost belongs to the pipeline, not to the wait it measures.
        let startedAt = recorder?.now
        task._diagnostics = recorder?.makeTaskRecord(for: task)
        guard !task._isFinished else {
            // The task gets started asynchronously in a `Task` and cancellation
            // can happen before the pipeline reached `startImageTask`. In that
            // case, the `cancel` method does not send the task event.
            return task._dispatch(.finished(.failure(.cancelled)))
        }
        guard !isInvalidated else {
            return task._process(.error(.pipelineInvalidated))
        }
        if let startedAt {
            task._diagnostics?.didStart(at: startedAt)
        }
        let worker = isDataTask ? makeTaskLoadData(for: task.request) : makeTaskLoadImage(for: task.request)
        // Important: the task has to be registered and reported as started
        // _before_ it subscribes to the worker. The worker can finish the task
        // synchronously (memory cache hit, local resource, and other paths that
        // require no async work), and the task has to be already in the list for
        // `removeTask` to remove it, and already started for the events to be
        // delivered in the correct order.
        task._node = tasks.append(task)
        imageTaskDidStart(task, isDataTask: isDataTask)
        onTaskStarted?(task)
        // `nil` if the worker is done already, in which case a task that failed
        // may have moved on to a fallback, and that's the one to hold on to.
        if let subscription = worker.subscribe(priority: task.priority.taskPriority, subscriber: task, { [weak task] in
            task?._process($0)
        }) {
            task._subscription = consume subscription
        }
    }

    // MARK: - Fallbacks

    // A fallback is per image task, above the task graph, for the same reason
    // the graph can coalesce: the tasks for one image share its load whatever
    // they fall back to, so none of it is in a key, and each asks the delegate
    // on its own when the load fails. A fallback is then a load like any other:
    // it coalesces, and it's cached, under its own keys.

    /// The load of the task's own request failed in a way another request
    /// could avoid.
    func imageTask(_ task: ImageTask, didFailWith error: Error) {
        fallBack(task, from: task.request, after: error, fallbackCount: 0, firstError: error)
    }

    private func fallBack(_ task: ImageTask, from failedRequest: ImageRequest, after error: Error, fallbackCount: Int, firstError: Error) {
        let context = FallbackContext(request: task.request, failedRequest: failedRequest, error: error, fallbackCount: fallbackCount)
        let operation: @ImagePipelineActor @Sendable () async -> Void = {
            let request = await self.delegate.fallbackRequest(for: context, pipeline: self)
            // The task can be cancelled while the delegate decides.
            guard !task._isFinished else { return }
            guard let request else {
                return task._finish(.failure(firstError))
            }
            self.load(request, for: task, after: error, fallbackCount: fallbackCount + 1, firstError: firstError)
        }
        // A delegate that answers without suspending, such as one that leaves
        // the method out, fails the task before this returns, as it would
        // without the delegate. Before OS 26, that takes a hop to the actor.
        if #available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *) {
            Task.immediate(operation: operation)
        } else {
            Task(operation: operation)
        }
    }

    private func load(_ request: ImageRequest, for task: ImageTask, after error: Error, fallbackCount: Int, firstError: Error) {
        task._diagnostics?.didFallBack(to: request, after: error)
        let worker = task.isDataTask ? makeTaskLoadData(for: request) : makeTaskLoadImage(for: request)
        // `nil` if the worker is done already, in which case the task may have
        // moved on to another fallback, and that's the one to hold on to.
        if let subscription = worker.subscribe(priority: task.priority.taskPriority, subscriber: task, { [weak task] event in
            guard let task else { return }
            guard case let .error(error) = event else {
                return task._process(event)
            }
            if error.isFailureOfSource {
                self.fallBack(task, from: request, after: error, fallbackCount: fallbackCount, firstError: firstError)
            } else {
                task._finish(.failure(firstError))
            }
        }) {
            task._subscription = consume subscription
        }
    }

    // MARK: - Image Task Events

    func imageTaskCancelCalled(_ task: ImageTask) {
        removeTask(task)
        task._subscription.take()?.unsubscribe()
        task._cancel()
    }

    private func removeTask(_ task: ImageTask) {
        guard let node = task._node else { return }
        tasks.remove(node)
        task._node = nil
    }

    func imageTaskUpdatePriorityCalled(_ task: ImageTask, priority: ImageRequest.Priority) {
        task._diagnostics?.recordPriority(priority)
        task._subscription?.setPriority(priority.taskPriority)
    }

    func imageTask(_ task: ImageTask, didProcessEvent event: ImageTask.Event, isDataTask: Bool) {
        switch event {
        case .finished:
            removeTask(task)
            // The worker is already done, so the subscription is dropped
            // rather than unsubscribed – there is nothing left to cancel.
            task._subscription = nil
        default: break
        }

        imageTask(task, didReceiveEvent: event, isDataTask: isDataTask)
    }

    // MARK: - Task Factory (Private)

    // When you request an image or image data, the pipeline creates a graph of tasks
    // (some tasks are added to the graph on demand).
    //
    // `loadImage()` call is represented by TaskLoadImage:
    //
    // TaskLoadImage -> TaskFetchOriginalImage -> TaskFetchOriginalData
    //
    // `loadData()` call is represented by TaskLoadData:
    //
    // TaskLoadData -> TaskFetchOriginalData
    //
    //
    // Each task represents a resource or a piece of work required to produce the
    // final result. The pipeline reduces the amount of duplicated work by coalescing
    // the tasks that represent the same work. For example, if you call `loadImage()`
    // and `loadData()` with the same request, only one `TaskFetchOriginalImageData`
    // is created. The work is split between tasks to minimize any duplicated work.

    func makeTaskLoadImage(for request: ImageRequest) -> AsyncTask<ImageResponse, Error>.Publisher {
        tasksLoadImage.publisherForKey(TaskLoadImageKey(request)) {
            TaskLoadImage(self, request, kind: .loadImage)
        }
    }

    func makeTaskLoadData(for request: ImageRequest) -> AsyncTask<ImageResponse, Error>.Publisher {
        tasksLoadData.publisherForKey(TaskLoadImageKey(request)) {
            TaskLoadData(self, request, kind: .loadData)
        }
    }

    func makeTaskFetchOriginalImage(for request: ImageRequest) -> AsyncTask<ImageResponse, Error>.Publisher {
        tasksFetchOriginalImage.publisherForKey(TaskFetchOriginalImageKey(request)) {
            TaskFetchOriginalImage(self, request, kind: .fetchOriginalImage)
        }
    }

    func makeTaskFetchOriginalData(for request: ImageRequest) -> AsyncTask<(Data, URLResponse?), Error>.Publisher {
        tasksFetchOriginalData.publisherForKey(TaskFetchOriginalDataKey(request)) {
            TaskFetchOriginalData(self, request, kind: .fetchOriginalData)
        }
    }

}
