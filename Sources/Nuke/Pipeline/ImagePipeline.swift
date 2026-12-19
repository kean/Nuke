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

    /// Set as soon as ``invalidate()`` is called, not once it reaches the
    /// actor: a memory cache hit finishes without visiting the actor, and a
    /// request made after the call must still fail.
    nonisolated var isInvalidated: Bool {
        _state.withLock { $0.isInvalidated }
    }

    /// Every task creation reads both, so they share a lock.
    nonisolated private let _state = OSAllocatedUnfairLock<(lastTaskID: UInt64, isInvalidated: Bool)>(initialState: (0, false))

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
        let isInvalidating: Bool = _state.withLock {
            defer { $0.isInvalidated = true }
            return !$0.isInvalidated
        }
        guard isInvalidating else { return }
        Task { @ImagePipelineActor in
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
    ///
    /// The progress updates that arrive faster than the main queue takes them
    /// are merged, so `onEvent` can skip some of them, but never the last one.
    nonisolated package func imageTask(
        with request: ImageRequest,
        onEvent: @escaping @MainActor @Sendable (ImageTask.Event, ImageTask) -> Void
    ) -> ImageTask {
        let delivery = MainQueueEventDelivery(onEvent)
        return makeStartedImageTask(with: request) { event, task in
            delivery.send(event, task: task)
        }
    }

    // MARK: - ImageTask (Internal)

    nonisolated func makeStartedImageTask(with request: ImageRequest, isDataTask: Bool = false, isPrefetch: Bool = false, onEvent: (@Sendable (ImageTask.Event, ImageTask) -> Void)? = nil) -> ImageTask {
        let (taskID, isInvalidated) = _state.withLock {
            $0.lastTaskID += 1
            return ($0.lastTaskID, $0.isInvalidated)
        }
        // The creation time is the one thing the diagnostics read off the actor.
        let task = ImageTask(taskID: taskID, request: request, isDataTask: isDataTask, isPrefetch: isPrefetch, pipeline: self, onEvent: onEvent, createdAt: recorder?.now)
        // Important to call it before `imageTaskStartCalled`
        imageTaskCreated(task, isDataTask: isDataTask)
        // A memory cache hit has nothing to wait for. Through the async/await
        // API, it finishes here, on the caller's thread, instead of queuing on
        // the actor behind every other task, so the hits don't serialize with
        // each other. The rest gain nothing from it: NukeUI, NukeExtensions,
        // and the prefetcher look the image up themselves before they start a
        // task, and a delegate or the diagnostics follow every task through
        // the actor.
        if onEvent == nil, !isPrefetch, !isDataTask, isDefaultDelegate, recorder == nil, !isInvalidated,
           let container = cache[request], !container.isPreview {
            task._finishBeforeStart(with: ImageResponse(container: container, request: request, cacheType: .memory))
            return task
        }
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
        // Important: the task has to be registered and reported as started
        // _before_ it subscribes to the worker. The worker can finish the task
        // synchronously (memory cache hit, local resource, and other paths that
        // require no async work), and the task has to be already in the list for
        // `removeTask` to remove it, and already started for the events to be
        // delivered in the correct order.
        task._node = tasks.append(task)
        imageTaskDidStart(task, isDataTask: isDataTask)
        onTaskStarted?(task)
        // A memory cache hit needs none of the task graph. With the
        // diagnostics on, `TaskLoadImage` records the lookup.
        var isMemoryCacheMiss = false
        if !isDataTask, recorder == nil {
            let container = cache[task.request]
            if let container, !container.isPreview {
                let response = ImageResponse(container: container, request: task.request, cacheType: .memory)
                return task._process(.value(response, isCompleted: true))
            }
            isMemoryCacheMiss = container == nil
        }
        let worker = isDataTask ? makeTaskLoadData(for: task.request) : makeTaskLoadImage(for: task.request, isMemoryCacheMiss: isMemoryCacheMiss)
        task._subscription = worker.subscribe(priority: task.priority.taskPriority, subscriber: task) { [weak task] in
            task?._process($0)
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

    /// - parameter isMemoryCacheMiss: `true` if the caller found nothing in the
    /// memory cache in this same job on the actor, so a new task doesn't look
    /// again. A task already in the pool has looked for itself.
    func makeTaskLoadImage(for request: ImageRequest, isMemoryCacheMiss: Bool = false) -> AsyncTask<ImageResponse, Error>.Publisher {
        tasksLoadImage.publisherForKey(TaskLoadImageKey(request)) {
            let task = TaskLoadImage(self, request, kind: .loadImage)
            task.isMemoryCacheMiss = isMemoryCacheMiss
            return task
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
