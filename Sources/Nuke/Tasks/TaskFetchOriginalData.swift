// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

/// The most the download buffer reserves up front, however large the server
/// says the response is. The buffer still grows past it as the bytes arrive.
private let maximumReservedCapacity: Int64 = 64 * 1024 * 1024

/// The actor schedules jobs by priority. Buffer callbacks together so a higher-QoS
/// completion cannot overtake bytes already delivered by the loader. A chunk
/// that arrives while the earlier ones still wait for the actor joins them,
/// so a busy actor gets one job per batch instead of one per chunk.
private struct DataLoadState {
    var firstChunk: (Data, URLResponse)?
    var overflow = ContiguousArray<(Data, URLResponse)>()
    var isCompleted = false
    var pendingCompletion = false
    var error: Error?
    var metrics: URLSessionTaskMetrics?
    var scheduledPriority: _Concurrency.TaskPriority?

    mutating func scheduleDrain() -> Bool {
        let priority = Task.currentPriority
        if let scheduledPriority, scheduledPriority >= priority { return false }
        scheduledPriority = priority
        return true
    }
}

/// Fetches original image from the data loader (`DataLoading`) and stores it
/// in the disk cache (`DataCaching`).
final class TaskFetchOriginalData: AsyncPipelineTask<(Data, URLResponse?)> {
    private var urlResponse: URLResponse?
    private var resumableData: ResumableData?
    private var resumedDataCount: Int64 = 0
    private var data = Data()
    private var dataLoadContinuation: UnsafeContinuation<Void, Error>?
    private var dataLoadCancellable: (any Cancellable)?
    private var dataLoadTask: Task<Void, Never>?
    /// The diagnostics stage of the download, from the moment it is enqueued.
    /// With a custom delegate, the queue admits `willLoadData` and the download
    /// together, so it is the delegate's stage that waits for the queue, and
    /// the download's begins once the delegate returns.
    private var downloadStage: Int?
    private var willLoadDataStage: Int?

    /// The `URLSessionTask` priority is a hint the server and the connection
    /// use to order the responses, so a task that gets more urgent while it
    /// runs passes that on. The queue only orders the tasks not yet started.
    override var priority: TaskPriority {
        didSet {
            guard oldValue != priority else { return }
            (dataLoadCancellable as? URLSessionTaskCancellable)?.task.priority = priority.urlSessionTaskPriority
        }
    }

    override func start() {
        if case .data(let closure) = request.resource {
            loadAsyncData(closure)
            return
        }

        guard let urlRequest = request.urlRequest, let url = urlRequest.url else {
            // A malformed URL prevented a URL request from being initiated.
            send(error: .dataLoadingFailed(error: URLError(.badURL)))
            return
        }

        if url.isLocalResource && pipeline.configuration.isLocalResourcesSupportEnabled {
            let stage = diagnostics?.beginStage(.download)
            do {
                let data = try Data(contentsOf: url)
                diagnostics?.endStage(stage) {
                    $0.source = .file
                    $0.bytes = Int64(data.count)
                }
                send(value: (data, nil), isCompleted: true)
            } catch {
                diagnostics?.endStage(stage) { $0.source = .file }
                send(error: .dataLoadingFailed(error: error))
            }
            return
        }

        loadData(urlRequest: urlRequest)
    }

    private func loadData(urlRequest: URLRequest) {
        if pipeline.isDefaultDelegate {
            downloadStage = diagnostics?.beginStage(.download, queued: true)
        } else {
            willLoadDataStage = diagnostics?.beginStage(.willLoadData, queued: true)
        }
        if request.options.contains(.skipDataLoadingQueue) {
            dataLoadTask = Task { @ImagePipelineActor in
                await self.performDataLoad(urlRequest: urlRequest)
            }
            onCancelled = { [weak self] in
                self?.dataLoadTask?.cancel()
            }
        } else {
            // Wrap data request in an operation to limit the maximum number of
            // concurrent data tasks.
            operation = pipeline.configuration.dataLoadingQueue.add(priority: priority) { [weak self] in
                guard let self else { return }
                await self.performDataLoad(urlRequest: urlRequest)
            }
        }
    }

    private func performDataLoad(urlRequest: URLRequest) async {
        guard !isDisposed else { return }

        // Read and remove resumable data from cache (we're going to insert it
        // back in the cache if the request fails to complete again).
        var urlRequest = urlRequest
        if pipeline.configuration.isResumableDataEnabled,
           let resumableData = ResumableDataStorage.shared.removeResumableData(for: request, pipeline: pipeline) {
            // Update headers to add "Range" and "If-Range" headers
            resumableData.resume(request: &urlRequest)
            // Save resumable data to be used later (before using it, the pipeline
            // verifies that the server returns "206 Partial Content")
            self.resumableData = resumableData
        }

        onCancelled = { [weak self] in
            guard let self else { return }
            self.dataLoadTask?.cancel()
            self.dataLoadCancellable?.cancel()
            if self.urlResponse != nil {
                // The task's record is captured right after this, and the
                // download stopped short: say how much of it arrived.
                self.diagnostics?.updateStage(self.downloadStage) { self.recordTransfer(in: &$0) }
            }
            self.tryToSaveResumableData()
            // A loader doesn't have to call the completion after `cancel()`,
            // so resume here to give back the data loading queue slot.
            self.finishDataLoad(error: CancellationError())
        }

        let dataLoader = pipeline.delegate.dataLoader(for: request, pipeline: pipeline)

        do {
            diagnostics?.startStage(willLoadDataStage)
            do {
                urlRequest = try await pipeline.willLoadData(for: request, urlRequest: urlRequest)
            } catch {
                diagnostics?.endStage(willLoadDataStage)
                throw error
            }
            diagnostics?.endStage(willLoadDataStage)
            // The task can get cancelled while the delegate is suspended.
            // `onCancelled` already ran, so there is nothing left to clean up.
            guard !isDisposed else { return }

            if pipeline.isDefaultDelegate {
                diagnostics?.startStage(downloadStage)
            } else {
                downloadStage = diagnostics?.beginStage(.download)
            }
            try await loadData(with: urlRequest, dataLoader: dataLoader)
            dataTaskDidFinish()
        } catch {
            if let error = error as? ImagePipeline.Error {
                dataTaskDidFinish(error: error)
            } else {
                dataTaskDidFinish(error: .dataLoadingFailed(error: error))
            }
        }
    }

    // This method was previously using `AsyncThrowingStream` but it turned out to be
    // sub-optimal in terms of the performance.
    private func loadData(with urlRequest: URLRequest, dataLoader: any DataLoading) async throws {
        try await withUnsafeThrowingContinuation { (continuation: UnsafeContinuation<Void, Error>) in
            dataLoadContinuation = continuation
            let state = OSAllocatedUnfairLock(initialState: DataLoadState())
            let didReceiveData: @Sendable (Data, URLResponse) -> Void = { [weak self] chunk, response in
                let schedule = state.withLock {
                    guard !$0.isCompleted else { return false }
                    if $0.firstChunk == nil {
                        $0.firstChunk = (chunk, response)
                    } else {
                        $0.overflow.append((chunk, response))
                    }
                    return $0.scheduleDrain()
                }
                if schedule {
                    Task { @ImagePipelineActor [weak self] in self?.drainDataLoad(state) }
                }
            }
            // Match each completion signature directly to avoid a wrapper closure per load.
            if downloadStage != nil, let dataLoader = dataLoader as? DataLoader {
                // The diagnostics are on: ask for what `URLSession` measured.
                dataLoadCancellable = dataLoader.loadData(with: urlRequest, priority: priority, didReceiveData: didReceiveData) { [weak self] error, metrics in
                    self?.completeDataLoad(state, error: error, metrics: metrics)
                }
                if let handle = dataLoadCancellable as? URLSessionTaskCancellable {
                    diagnostics?.updateStage(downloadStage) { $0.urlSessionTaskID = handle.task.taskIdentifier }
                }
            } else if let dataLoader = dataLoader as? DataLoader {
                dataLoadCancellable = dataLoader.loadData(with: urlRequest, priority: priority, didReceiveData: didReceiveData) { [weak self] error in
                    self?.completeDataLoad(state, error: error, metrics: nil)
                }
            } else {
                dataLoadCancellable = dataLoader.loadData(with: urlRequest, didReceiveData: didReceiveData) { [weak self] error in
                    self?.completeDataLoad(state, error: error, metrics: nil)
                }
            }
        }
    }

    private nonisolated func completeDataLoad(_ state: OSAllocatedUnfairLock<DataLoadState>, error: Error?, metrics: URLSessionTaskMetrics?) {
        let schedule = state.withLock {
            guard !$0.isCompleted else { return false }
            $0.isCompleted = true
            $0.pendingCompletion = true
            $0.error = error
            $0.metrics = metrics
            return $0.scheduleDrain()
        }
        if schedule {
            Task { @ImagePipelineActor [weak self] in self?.drainDataLoad(state) }
        }
    }

    /// A live load must allow the next callback to schedule another drain. After
    /// completion the batch is final, even if an earlier drain is still queued.
    private func drainDataLoad(_ state: OSAllocatedUnfairLock<DataLoadState>) {
        let batch = state.withLock {
            let batch = $0
            $0.firstChunk = nil
            $0.overflow = []
            $0.pendingCompletion = false
            if !$0.isCompleted { $0.scheduledPriority = nil }
            return batch
        }
        if let (chunk, response) = batch.firstChunk {
            dataTaskDidReceive(chunk: chunk, response: response, more: batch.overflow)
        }
        if batch.pendingCompletion {
            finishDataLoad(error: batch.error, urlSessionMetrics: batch.metrics)
        }
    }

    /// Appends the chunks of one batch, then reports them as one progress
    /// update: the chunks that waited for the actor together have nothing to
    /// report in between.
    private func dataTaskDidReceive(chunk: Data, response: URLResponse, more: ContiguousArray<(Data, URLResponse)>) {
        guard dataLoadContinuation != nil, !isDisposed else { return }
        diagnostics?.recordFirstByte(downloadStage, statusCode: (response as? HTTPURLResponse)?.statusCode)
        var response = response
        do {
            if urlResponse == nil {
                try dataTask(didReceiveResponse: response)
            }
            try dataTask(didReceiveData: chunk, response: response)
            for (chunk, next) in more {
                try dataTask(didReceiveData: chunk, response: next)
                response = next
            }
        } catch {
            dataLoadCancellable?.cancel()
            finishDataLoad(error: error)
            return
        }
        dataTaskDidReceiveData(response: response)
    }

    private func finishDataLoad(error: Swift.Error?, urlSessionMetrics: URLSessionTaskMetrics? = nil) {
        guard let continuation = dataLoadContinuation else { return }
        dataLoadContinuation = nil
        dataLoadCancellable = nil
        if let urlSessionMetrics {
            diagnostics?.updateStage(downloadStage) { stage in
                if let taskID = stage.urlSessionTaskID {
                    stage.urlSessionMetrics = .init(urlSessionMetrics, urlSessionTaskID: taskID)
                }
            }
        }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    /// Processes the initial response. Returns `false` if the size limit is
    /// exceeded early (based on expected content length).
    private func dataTask(didReceiveResponse response: URLResponse) throws(ImagePipeline.Error) {
        // See if the server confirmed that the resumable data can be used
        if let resumableData, ResumableData.isResumedResponse(response) {
            switch resumableData.offset(of: response) {
            case 0?:
                break // The server sent all of it
            case let offset?:
                data = resumableData.data
                resumedDataCount = offset
            case nil:
                // The bytes it sent don't go after the saved ones, which are
                // dropped, so that the next attempt downloads all of it.
                self.resumableData = nil
                throw .dataLoadingFailed(error: URLError(.badServerResponse))
            }
        }
        resumableData = nil // Get rid of resumable data

        // Check the expected size early to avoid a large `reserveCapacity`
        // allocation when the server reports a content length above the limit.
        let expectedSize = self.expectedSize(of: response)
        if let maximumResponseDataSize = pipeline.configuration.maximumResponseDataSize {
            if expectedSize > 0, expectedSize > maximumResponseDataSize {
                throw .dataDownloadExceededMaximumSize
            }
        }
        if resumedDataCount > 0, expectedSize > 0 {
            data.reserveCapacity(Int(min(expectedSize, maximumReservedCapacity)))
        }
    }

    /// The size of the whole resource: the advertised content length plus the
    /// resumed bytes. Saturates, since Foundation reports a content length it
    /// can't represent as `Int64.max`.
    private func expectedSize(of response: URLResponse) -> Int64 {
        let (size, isOverflow) = response.expectedContentLength.addingReportingOverflow(resumedDataCount)
        return isOverflow ? .max : size
    }

    /// Appends a data chunk. Throws when the size limit is exceeded.
    private func dataTask(didReceiveData chunk: Data, response: URLResponse) throws(ImagePipeline.Error) {
        // Append data and save response
        if data.isEmpty {
            data = chunk
            if response.expectedContentLength > chunk.count {
                data.reserveCapacity(Int(min(response.expectedContentLength, maximumReservedCapacity)))
            }
        } else {
            data.append(chunk)
        }
        urlResponse = response

        if let maximumResponseDataSize = pipeline.configuration.maximumResponseDataSize, data.count > maximumResponseDataSize {
            throw .dataDownloadExceededMaximumSize
        }
    }

    /// Reports the data received so far.
    private func dataTaskDidReceiveData(response: URLResponse) {
        let expectedSize = expectedSize(of: response)
        send(progress: TaskProgress(completed: Int64(data.count), total: expectedSize))

        // If the image hasn't been fully loaded yet, give decoder a chance
        // to decode the data chunk. In case `expectedContentLength` is `0`,
        // progressive decoding doesn't run.
        guard data.count < expectedSize else { return }
        send(value: (data, response))
    }

    private func dataTaskDidFinish(error: ImagePipeline.Error? = nil) {
        guard !isDisposed else { return }

        diagnostics?.endStage(downloadStage) { recordTransfer(in: &$0) }

        if let error {
            tryToSaveResumableData()
            send(error: error)
            return
        }

        // Sanity check, should never happen in practice
        guard !data.isEmpty else {
            send(error: .dataIsEmpty)
            return
        }

        // Store in data cache
        storeDataInCacheIfNeeded(data)

        send(value: (data, urlResponse), isCompleted: true)
    }

    /// Stamps the download stage with what it got, and from where.
    private func recordTransfer(in stage: inout ImagePipeline.Diagnostics.Stage) {
        // `URLSession` collects its metrics before the completion, so once
        // they are in they say whether the bytes came off the network or out
        // of the session's own cache.
        stage.source = stage.urlSessionMetrics?.isServedFromCache == true ? .httpCache : .network
        stage.bytes = Int64(data.count)
        stage.resumedBytes = resumedDataCount
        if let urlResponse, urlResponse.expectedContentLength >= 0 {
            stage.expectedBytes = expectedSize(of: urlResponse)
        }
    }

    // MARK: Async Data Loading

    private func loadAsyncData(_ fetch: @Sendable @escaping () async throws -> Data) {
        downloadStage = diagnostics?.beginStage(.download, queued: true)
        if request.options.contains(.skipDataLoadingQueue) {
            dataLoadTask = Task {
                await self.performAsyncDataLoad(fetch)
            }
            onCancelled = { [weak self] in
                self?.dataLoadTask?.cancel()
            }
        } else {
            operation = pipeline.configuration.dataLoadingQueue.add(priority: priority) { [weak self] in
                await self?.performAsyncDataLoad(fetch)
            }
        }
    }

    private func performAsyncDataLoad(_ fetch: @Sendable @escaping () async throws -> Data) async {
        guard !isDisposed else { return }
        diagnostics?.startStage(downloadStage)
        do {
            let data = try await fetch()
            diagnostics?.endStage(downloadStage) {
                $0.source = .closure
                $0.bytes = Int64(data.count)
            }
            asyncDataDidFinish(data)
        } catch {
            diagnostics?.endStage(downloadStage) { $0.source = .closure }
            send(error: .dataLoadingFailed(error: error))
        }
    }

    private func asyncDataDidFinish(_ data: Data) {
        guard !data.isEmpty else {
            send(error: .dataIsEmpty)
            return
        }
        storeDataInCacheIfNeeded(data)
        send(value: (data, nil), isCompleted: true)
    }

    private func asyncDataDidFail(_ error: Error) {
        send(error: .dataLoadingFailed(error: error))
    }

    private func tryToSaveResumableData() {
        // Try to save resumable data in case the task was cancelled
        // (`URLError.cancelled`) or failed to complete with other error.
        guard pipeline.configuration.isResumableDataEnabled else { return }
        if let response = urlResponse, !data.isEmpty,
           let resumableData = ResumableData(response: response, data: data, resumedDataCount: resumedDataCount) {
            ResumableDataStorage.shared.storeResumableData(resumableData, for: request, pipeline: pipeline)
        } else if let resumableData {
            // The request ended before the server responded – put the data that
            // `performDataLoad` took out of the storage back where it was.
            ResumableDataStorage.shared.storeResumableData(resumableData, for: request, pipeline: pipeline)
        }
    }
}

extension AsyncPipelineTask where Value == (Data, URLResponse?) {
    /// Call it before sending the data: whether to store it depends on the
    /// subscribers, which are gone once the task completes.
    func storeDataInCacheIfNeeded(_ data: Data) {
        let request = makeSanitizedRequest()
        guard let dataCache = pipeline.delegate.dataCache(for: request, pipeline: pipeline), shouldStoreDataInDiskCache() else {
            return
        }
        let key = pipeline.cache.makeDataCacheKey(for: request)
        let stage = diagnostics?.beginStage(.diskStore)
        // If the delegate suspends, the job may finish first, which ends the
        // stage: the job didn't wait for the rest.
        pipeline.willCache(data: data, image: nil, for: request) { [diagnostics] data in
            guard let data else {
                diagnostics?.endStage(stage) { $0.cacheKey = diagnosticsDigest(of: key) }
                return
            }
            // Important! Storing directly ignoring `ImageRequest.Options`.
            dataCache.storeData(data, for: key)
            diagnostics?.endStage(stage) {
                $0.cacheKey = diagnosticsDigest(of: key)
                $0.bytes = Int64(data.count)
            }
        }
    }

    /// Returns a request that doesn't contain any information non-related
    /// to data loading.
    private func makeSanitizedRequest() -> ImageRequest {
        var request = request
        request.processors = []
        request.thumbnail = nil
        return request
    }

    private func shouldStoreDataInDiskCache() -> Bool {
        guard containsImageTask(where: { !$0.request.options.contains(.disableDiskCacheWrites) }) else {
            return false
        }
        guard !(request.url?.isLocalResource ?? false) else {
            return false
        }
        switch pipeline.configuration.dataCachePolicy {
        case .automatic:
            return containsImageTask { $0.request.processors.isEmpty }
        case .storeOriginalData:
            return true
        case .storeEncodedImages:
            return false
        case .storeAll:
            return true
        }
    }
}
