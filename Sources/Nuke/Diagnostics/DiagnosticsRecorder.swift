// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

// MARK: - Recorder

extension ImagePipeline.Diagnostics {
    /// Records the diagnostics of one pipeline.
    ///
    /// The records are written on the pipeline actor, where the task graph
    /// already runs, so they need no locks. The one lock guards the surface
    /// the app reaches from anywhere: the runtime switch.
    ///
    /// Time is read from `ContinuousClock`, which keeps counting through
    /// sleep, and written as seconds since 1970 against the anchor taken
    /// when the recorder was created.
    @ImagePipelineActor
    final class Recorder {
        nonisolated let pipelineID: UUID

        nonisolated private let anchorInstant = ContinuousClock.now
        nonisolated private let anchorTime = Date().timeIntervalSince1970
        nonisolated private let _isEnabled = OSAllocatedUnfairLock(initialState: true)

        /// `nil` if the pipeline sends no signposts.
        private let signposter: OSSignposter?
        /// `nil` if the pipeline logs nothing.
        private let logger: Logger?
        private var nextJobID: UInt64 = 0

        /// Test hook, called on ``logQueue``.
        var onLog: (@Sendable (String) -> Void)?

        /// Where the lines are made and logged, in the order the tasks
        /// finished. A line takes tens of microseconds to make, more than a
        /// memory cache hit, and the actor has better things to do.
        nonisolated static let logQueue = DispatchQueue(label: "com.github.kean.Nuke.ImagePipeline.DiagnosticsLog", qos: .utility)

        nonisolated init(pipelineID: UUID, signpostLog: OSLog?, isLoggingEnabled: Bool = false) {
            self.pipelineID = pipelineID
            self.signposter = signpostLog.map(OSSignposter.init(logHandle:))
            self.logger = isLoggingEnabled ? Logger(subsystem: "com.github.kean.Nuke.ImagePipeline", category: "Tasks") : nil
        }

        /// The runtime switch, which the app reaches from any thread.
        nonisolated var isEnabled: Bool {
            get { _isEnabled.withLock { $0 } }
            set { _isEnabled.withLock { $0 = newValue } }
        }

        /// Now, in seconds since 1970.
        nonisolated var now: TimeInterval { time(.now) }

        /// Seconds since 1970.
        nonisolated func time(_ instant: ContinuousClock.Instant) -> TimeInterval {
            anchorTime + (instant - anchorInstant).timeInterval
        }

        /// Starts recording a task, or returns `nil` if the runtime switch is
        /// off. The switch is read here, once per task.
        func makeTaskRecord(for task: ImageTask) -> TaskRecord? {
            guard isEnabled else { return nil }
            return TaskRecord(task: task, recorder: self, signposter: signposter)
        }

        /// Starts recording a job. A job is recorded when the task or the job
        /// that creates it is, rather than by the switch, so a task is either
        /// recorded in full or not at all however the switch flips meanwhile.
        func makeJobRecord(kind: Job.Kind, request: ImageRequest) -> JobRecord {
            nextJobID += 1
            return JobRecord(id: nextJobID, kind: kind, request: request, recorder: self, signposter: signposter)
        }

        /// Logs the line of a task that finished, on ``logQueue``, so it can
        /// come after what the task's handlers log. It's public in the log:
        /// the system would otherwise print `<private>` to everyone but an
        /// attached debugger, and ``ImageTask/Metrics/summary`` leaves out
        /// what can't be public.
        func log(_ metrics: ImageTask.Metrics) {
            guard let logger else { return }
            let onLog = self.onLog
            Self.logQueue.async {
                let summary = metrics.summary
                onLog?(summary)
                if metrics.outcome == .failure {
                    logger.error("\(summary, privacy: .public)")
                } else {
                    logger.notice("\(summary, privacy: .public)")
                }
            }
        }
    }
}

// MARK: - TaskRecord

extension ImagePipeline.Diagnostics {
    /// What one task waited on. Finished into an ``ImageTask/Metrics``
    /// snapshot before the terminal event is dispatched.
    @ImagePipelineActor
    final class TaskRecord {
        let recorder: Recorder
        let taskID: UInt64
        let kind: ImageTask.Metrics.Kind
        let label: String?
        let request: ImageTask.Metrics.RequestSummary
        /// Seconds since 1970.
        let createdAt: TimeInterval
        private(set) var startedAt: TimeInterval?
        private(set) var rootJob: JobRecord?
        /// The task joined work a task the switch left out had started, which
        /// has no record to attach to.
        var didJoinUnrecordedWork = false
        var previewCount = 0
        private var priorityHistory: [PriorityChange] = []
        private let signposter: OSSignposter?
        private var signpostInterval: OSSignpostIntervalState?

        init(task: ImageTask, recorder: Recorder, signposter: OSSignposter?) {
            self.recorder = recorder
            self.taskID = task.taskID
            self.kind = task._kind
            self.label = task.request.label
            self.request = ImageTask.Metrics.RequestSummary(task.request)
            self.createdAt = task._createdAt ?? recorder.now
            self.signposter = signposter
            if let signposter {
                let request = task.request
                signpostInterval = signposter.beginInterval("ImageTask", id: signposter.makeSignpostID(), "\("#\(task.taskID) \(request.signpostMessage)", privacy: .public)")
            }
        }

        /// The pipeline started working on the task, at the given time.
        /// Taking the time instead of reading the clock here keeps the cost
        /// of building this record out of the wait that the record reports.
        func didStart(at time: TimeInterval) {
            startedAt = time
        }

        /// The task subscribed to its root job.
        func didAttach(to job: JobRecord) {
            rootJob = job
        }

        func recordPriority(_ priority: ImageRequest.Priority) {
            priorityHistory.append(PriorityChange(at: recorder.now, priority: priority))
        }

        /// Captures the record. Called once, when the task finishes.
        func finish(with result: Result<ImageResponse, ImagePipeline.Error>) -> ImageTask.Metrics {
            let now = recorder.now

            var jobs: [Job] = []
            var job = rootJob
            while let current = job {
                jobs.append(current.makeSnapshot(for: self, at: now))
                job = current.parent
            }

            let outcome: Outcome
            var error: ErrorSummary?
            var image: ImageTask.Metrics.ImageSummary?
            switch result {
            case .success(let response):
                outcome = .success
                image = ImageTask.Metrics.ImageSummary(response.container)
            case .failure(let failure) where failure.isCancelled:
                outcome = .cancelled
            case .failure(let failure):
                outcome = .failure
                error = ErrorSummary(failure)
            }

            let source = outcome == .success ? Self.source(of: jobs) : nil
            if let signpostInterval {
                let message = source.map { "\(outcome.rawValue) \($0.rawValue)" } ?? outcome.rawValue
                signposter?.endInterval("ImageTask", signpostInterval, "\(message, privacy: .public)")
            }

            let metrics = ImageTask.Metrics(
                schemaVersion: ImagePipeline.Diagnostics.schemaVersion,
                pipelineID: recorder.pipelineID,
                taskID: taskID,
                kind: kind,
                label: label,
                request: request,
                createdAt: createdAt,
                startedAt: startedAt,
                endedAt: now,
                duration: now - createdAt,
                outcome: outcome,
                error: error,
                source: source,
                isCoalesced: didJoinUnrecordedWork || jobs.contains { $0.joinedAt != nil },
                rootJobID: rootJob?.id,
                previewCount: previewCount,
                priorityHistory: priorityHistory,
                bytes: Self.bytes(of: jobs),
                image: image,
                jobs: jobs
            )
            recorder.log(metrics)
            return metrics
        }

        /// The deepest stage that produced the image or its data decides:
        /// a processed image built from an original found on disk came from
        /// the disk.
        private static func source(of jobs: [Job]) -> Source? {
            var source: Source?
            for job in jobs {
                for stage in job.stages {
                    switch stage.kind {
                    case .download:
                        source = stage.source ?? source
                    case .diskLookup where stage.result == .hit:
                        source = .disk
                    case .memoryLookup where stage.result == .hit && stage.isProgressive != true:
                        source = .memory
                    default:
                        break
                    }
                }
            }
            return source
        }

        private static func bytes(of jobs: [Job]) -> ImageTask.Metrics.Bytes? {
            for job in jobs.reversed() {
                for stage in job.stages where stage.kind == .download {
                    guard let bytes = stage.bytes else { continue }
                    return ImageTask.Metrics.Bytes(downloaded: bytes, resumed: stage.resumedBytes ?? 0, expected: stage.expectedBytes ?? bytes)
                }
            }
            return nil
        }
    }
}

// MARK: - JobRecord

extension ImagePipeline.Diagnostics {
    /// One piece of shared work, recorded once into the ``Job`` it becomes.
    /// Every task that waits on it captures a copy, stamped with what is true
    /// for that task.
    @ImagePipelineActor
    final class JobRecord {
        let recorder: Recorder
        /// The job as it is recorded. The fields a task decides – the time it
        /// joined, and what it waited for – are stamped on its copy.
        private var job: Job
        /// The job this one subscribed to.
        private(set) var parent: JobRecord?
        /// Every task that reached the job, in the order they did. Every
        /// record of the job carries the list, so they share this one rather
        /// than each making a copy: with N coalesced tasks, that's N lists of
        /// N IDs.
        private var taskIDs: [UInt64] = []
        /// When each task that joined the job did. A task that isn't here
        /// reached the job by creating it.
        private var joinedAt: [UInt64: TimeInterval] = [:]
        /// `nil` if the job sends no signposts.
        private let signposter: OSSignposter?
        private var signpostInterval: OSSignpostIntervalState?
        /// The intervals of the stages that are running, by index.
        private var stageSignpostIntervals: [Int: OSSignpostIntervalState] = [:]

        var id: UInt64 { job.id }

        init(id: UInt64, kind: Job.Kind, request: ImageRequest, recorder: Recorder, signposter: OSSignposter?) {
            self.recorder = recorder
            self.job = Job(
                id: id,
                kind: kind,
                processors: request.processors.map(\.identifier),
                createdByTaskID: 0,
                createdAt: recorder.now
            )
            self.signposter = signposter
            if let signposter {
                signpostInterval = signposter.beginInterval(kind.signpostName, id: signposter.makeSignpostID(), "\("job \(id) \(request.signpostMessage)", privacy: .public)")
            }
        }

        // MARK: Subscribers

        func didSubscribe(_ subscriber: AnyObject, didJoin: Bool) {
            (subscriber as? any DiagnosticsSubscriber)?.diagnosticsDidSubscribe(to: self, didJoin: didJoin)
        }

        /// An image task subscribed to the job.
        func attach(task: TaskRecord, didJoin: Bool) {
            addJoin(task.taskID, at: didJoin ? recorder.now : nil)
            task.didAttach(to: self)
        }

        /// Another job subscribed to this one, which makes this one its parent.
        func attach(child: JobRecord, didJoin: Bool) {
            child.parent = self
            child.job.parentID = job.id
            if didJoin {
                let now = recorder.now
                for taskID in child.taskIDs {
                    addJoin(taskID, at: now)
                }
            } else {
                // Created on behalf of the tasks the child already has, who
                // reached it at the same time they reached the child.
                taskIDs = child.taskIDs
                joinedAt = child.joinedAt
            }
        }

        private func addJoin(_ taskID: UInt64, at joinedAt: TimeInterval?) {
            taskIDs.append(taskID)
            if let joinedAt {
                self.joinedAt[taskID] = joinedAt
            }
            parent?.addJoin(taskID, at: joinedAt ?? recorder.now)
        }

        // MARK: Lifecycle

        func finish(_ outcome: Outcome, error: ImagePipeline.Error? = nil) {
            guard job.endedAt == nil else { return }
            let now = recorder.now
            job.endedAt = now
            job.outcome = outcome
            job.error = error.map(ErrorSummary.init)
            // The work that was running is cancelled along with the job.
            for index in job.stages.indices {
                job.stages[index].end(at: now)
                endStageSignpost(index)
            }
            if let signpostInterval {
                signposter?.endInterval(job.kind.signpostName, signpostInterval, "\(outcome.rawValue, privacy: .public)")
            }
        }

        func recordPriority(_ priority: TaskPriority) {
            let priority = priority.requestPriority
            guard job.priorityHistory.last?.priority != priority else { return }
            job.priorityHistory.append(PriorityChange(at: recorder.now, priority: priority))
        }

        // MARK: Stages

        /// Appends a stage and returns its index, which is stable: stages are
        /// never removed.
        @discardableResult
        func beginStage(_ kind: Stage.Kind, queued: Bool = false) -> Int {
            let now = recorder.now
            job.stages.append(Stage(kind: kind, queuedAt: queued ? now : nil, startedAt: queued ? nil : now))
            let index = job.stages.count - 1
            if !queued {
                beginStageSignpost(index)
            }
            return index
        }

        /// The queued stage left its queue.
        func startStage(_ index: Int?) {
            guard let index else { return }
            job.stages[index].startedAt = recorder.now
            beginStageSignpost(index)
        }

        func updateStage(_ index: Int?, _ update: (inout Stage) -> Void) {
            guard let index else { return }
            update(&job.stages[index])
        }

        func endStage(_ index: Int?, _ update: (inout Stage) -> Void = { _ in }) {
            guard let index else { return }
            update(&job.stages[index])
            job.stages[index].end(at: recorder.now)
            endStageSignpost(index)
        }

        /// Records a stage that ran synchronously, from `start` to now.
        func recordStage(_ kind: Stage.Kind, from start: ContinuousClock.Instant, _ update: (inout Stage) -> Void = { _ in }) {
            var stage = Stage(kind: kind, queuedAt: nil, startedAt: recorder.time(start))
            update(&stage)
            stage.end(at: recorder.now)
            job.stages.append(stage)
            // It is over by now, so it is an event, not an interval.
            let id = job.id
            signposter?.emitEvent(kind.signpostName, "\("job \(id) \(stage.signpostMessage)", privacy: .public)")
        }

        /// The first chunk of a download arrived.
        func recordFirstByte(_ index: Int?, statusCode: Int?) {
            let now = recorder.now
            updateStage(index) {
                guard $0.firstByteAt == nil else { return }
                $0.firstByteAt = now
                $0.statusCode = statusCode
            }
        }

        func endDecodeStage(_ index: Int?, result: Result<ImageResponse, ImagePipeline.Error>, decoder: any ImageDecoding, context: ImageDecodingContext, workDuration: TimeInterval?) {
            endStage(index) {
                $0.decoder = diagnosticsTypeName(of: decoder)
                $0.isProgressive = !context.isCompleted
                $0.workDuration = workDuration
                if case .success(let response) = result {
                    $0.setOutput(response.container)
                }
            }
        }

        // MARK: Signposts

        private func beginStageSignpost(_ index: Int) {
            guard let signposter else { return }
            let id = job.id
            stageSignpostIntervals[index] = signposter.beginInterval(job.stages[index].kind.signpostName, id: signposter.makeSignpostID(), "job \(id)")
        }

        private func endStageSignpost(_ index: Int) {
            guard let interval = stageSignpostIntervals.removeValue(forKey: index) else { return }
            let stage = job.stages[index]
            signposter?.endInterval(stage.kind.signpostName, interval, "\(stage.signpostMessage, privacy: .public)")
        }

        // MARK: Snapshot

        /// - parameter task: The task the copy belongs to.
        /// - parameter taskEnd: The end of the task, which the attributed
        /// durations are clamped to.
        func makeSnapshot(for task: TaskRecord, at taskEnd: TimeInterval) -> Job {
            var copy = job
            // The first task is the creator only if it didn't join: the task
            // that created the job may not have been recorded.
            copy.createdByTaskID = taskIDs.first.flatMap { joinedAt[$0] == nil ? $0 : nil } ?? 0
            copy.taskIDs = taskIDs
            copy.joinedAt = joinedAt[task.taskID]
            copy.stages = job.stages.map { $0.attributed(joinedAt: copy.joinedAt, taskEnd: taskEnd) }
            return copy
        }
    }
}

// MARK: - Stage

extension ImagePipeline.Diagnostics.Stage {
    /// Records what a decode, process, or decompress stage produced.
    mutating func setOutput(_ container: ImageContainer) {
        pixels = container.image.diagnosticsPixelSize
        format = container.type?.diagnosticsName
    }

    /// Closes the stage, if it is running. A stage that never left its queue
    /// has nothing to measure.
    mutating func end(at now: TimeInterval) {
        guard let startedAt, duration == nil else { return }
        duration = max(0, now - startedAt)
    }

    /// The copy one task carries: the same stage with the share of its
    /// duration the task waited for. The work that ran before the task
    /// joined, or after the task ended, is not the task's to pay for.
    func attributed(joinedAt: TimeInterval?, taskEnd: TimeInterval) -> Self {
        guard let startedAt else { return self }
        let duration = duration ?? max(0, taskEnd - startedAt)
        let joinWait = max(0, (joinedAt ?? startedAt) - startedAt)
        let overrun = max(0, (startedAt + duration) - taskEnd)
        var copy = self
        copy.attributedDuration = max(0, duration - joinWait - overrun)
        return copy
    }
}

// MARK: - Subscribers

/// A subscriber of an `AsyncTask` that the diagnostics attach to the job:
/// an image task, or a job acting on behalf of its tasks.
@ImagePipelineActor
protocol DiagnosticsSubscriber: AnyObject {
    func diagnosticsDidSubscribe(to job: ImagePipeline.Diagnostics.JobRecord, didJoin: Bool)
}

extension ImageTask: DiagnosticsSubscriber {
    func diagnosticsDidSubscribe(to job: ImagePipeline.Diagnostics.JobRecord, didJoin: Bool) {
        guard let record = _diagnostics else { return }
        job.attach(task: record, didJoin: didJoin)
    }
}

extension AsyncTask: DiagnosticsSubscriber {
    func diagnosticsDidSubscribe(to job: ImagePipeline.Diagnostics.JobRecord, didJoin: Bool) {
        guard let diagnostics else { return }
        job.attach(child: diagnostics, didJoin: didJoin)
    }
}
