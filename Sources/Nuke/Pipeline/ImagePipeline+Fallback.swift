// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation

extension ImagePipeline {
    /// A load of an image task that failed, for the delegate to decide what
    /// the task loads instead.
    ///
    /// See ``ImagePipeline/Delegate-swift.protocol/fallbackRequest(for:pipeline:)``.
    public struct FallbackContext: Sendable {
        /// The request the task was created with: ``ImageTask/request``.
        public let request: ImageRequest

        /// The request whose load failed: ``request``, or the fallback the
        /// delegate returned last.
        public let failedRequest: ImageRequest

        /// Why the load failed, once any retries were over.
        public let error: ImagePipeline.Error

        /// The number of fallbacks the task has loaded so far: `0` when the
        /// load of ``request`` failed.
        public let fallbackCount: Int

        /// Returns a request that loads the image from the given URL the way
        /// ``request`` loads its own: with its processors, thumbnail, scale,
        /// options, and user info.
        ///
        /// A custom ``ImageRequest/imageID`` stays behind, so the image has
        /// entries of its own in the caches, and can't take the place of the
        /// image of ``request``.
        public func makeRequest(url: URL?) -> ImageRequest {
            request.withResource(.url(url))
        }

        /// Returns a request that loads the image with the given `URLRequest`
        /// the way ``request`` loads its own. See ``makeRequest(url:)``.
        public func makeRequest(urlRequest: URLRequest) -> ImageRequest {
            request.withResource(.urlRequest(urlRequest))
        }
    }
}
