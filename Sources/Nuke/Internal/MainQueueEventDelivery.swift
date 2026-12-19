// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

/// Calls a handler with the events of one image task on the main queue, in the
/// order the pipeline sends them.
///
/// The events that arrive while earlier ones still wait for the main queue go
/// in the same block, and a progress update replaces the one right before it,
/// which nobody has seen yet. A download that reports progress for every chunk
/// then costs one main-queue block per turn of the main run loop, not one per
/// chunk, whether or not anything on the screen shows the progress.
final class MainQueueEventDelivery: Sendable {
    private let handler: @MainActor @Sendable (ImageTask.Event, ImageTask) -> Void
    private let pending = OSAllocatedUnfairLock(initialState: Pending())

    /// The first event is kept apart from the rest so that a block with a
    /// single event, the usual case, allocates no array.
    private struct Pending {
        var first: ImageTask.Event?
        var rest = ContiguousArray<ImageTask.Event>()
    }

    init(_ handler: @escaping @MainActor @Sendable (ImageTask.Event, ImageTask) -> Void) {
        self.handler = handler
    }

    /// Called on the pipeline's actor, one event at a time.
    func send(_ event: ImageTask.Event, task: ImageTask) {
        let isScheduled = pending.withLock { pending in
            guard let first = pending.first else {
                pending.first = event
                return false
            }
            if case .progress = event {
                if pending.rest.isEmpty, case .progress = first {
                    pending.first = event
                    return true
                }
                if case .progress? = pending.rest.last {
                    pending.rest[pending.rest.count - 1] = event
                    return true
                }
            }
            pending.rest.append(event)
            return true
        }
        guard !isScheduled else { return }
        let work: @MainActor @Sendable () -> Void = {
            self.deliver(to: task)
        }
        DispatchQueue.main.async(execute: work)
    }

    @MainActor private func deliver(to task: ImageTask) {
        let (first, rest) = pending.withLock {
            (exchange(&$0.first, with: nil), exchange(&$0.rest, with: []))
        }
        guard let first else { return }
        handler(first, task)
        for event in rest {
            handler(event, task)
        }
    }
}
