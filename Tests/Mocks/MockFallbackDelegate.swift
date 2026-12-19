// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os
import Nuke

/// Answers ``ImagePipeline/Delegate-swift.protocol/fallbackRequest(for:pipeline:)``
/// with the given closure, and records what it was asked.
final class MockFallbackDelegate: ImagePipeline.Delegate, Sendable {
    /// The failed loads the pipeline asked about, in order.
    var contexts: [ImagePipeline.FallbackContext] { _contexts.withLock { $0 } }

    private let handler: @Sendable (ImagePipeline.FallbackContext) async -> ImageRequest?
    private let _contexts = OSAllocatedUnfairLock<[ImagePipeline.FallbackContext]>(initialState: [])

    /// - parameter handler: Returns the request to load, or `nil` to fail the
    ///   task.
    init(handler: @escaping @Sendable (ImagePipeline.FallbackContext) async -> ImageRequest?) {
        self.handler = handler
    }

    /// A delegate that moves on to the given URLs in order, each loaded the
    /// way the task's request is.
    convenience init(urls: [URL]) {
        self.init { context in
            guard context.fallbackCount < urls.count else { return nil }
            return context.makeRequest(url: urls[context.fallbackCount])
        }
    }

    func fallbackRequest(for context: ImagePipeline.FallbackContext, pipeline: ImagePipeline) async -> ImageRequest? {
        _contexts.withLock { $0.append(context) }
        return await handler(context)
    }
}
