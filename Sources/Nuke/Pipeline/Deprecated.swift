// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation

// MARK: - Deprecated in Nuke 14

extension ImagePipeline.Configuration {
    /// Enables the rate limiter.
    ///
    /// - warning: Deprecated in Nuke 14.0. The pipeline no longer has a rate
    /// limiter, and setting this does nothing.
    @available(*, deprecated, message: "Deprecated in Nuke 14.0. The pipeline no longer has a rate limiter, and setting this does nothing.")
    public var isRateLimiterEnabled: Bool {
        get { false }
        set { _ = newValue } // The rate limiter is gone.
    }
}

// MARK: - Removed in Nuke 14
//
// Removed APIs are kept as unavailable stubs that name their replacement: the
// message goes straight into the compiler error, and `renamed:` also becomes an
// Xcode fix-it. They are deleted two major versions after the removal.
//
// A setter never reads `newValue`: it only exists to keep the shape of the
// property it replaces, which was settable.

// swiftlint:disable unused_setter_value

/// - warning: Renamed to ``ImagePipeline/Delegate``.
@available(*, unavailable, renamed: "ImagePipeline.Delegate")
public typealias ImagePipelineDelegate = ImagePipeline.Delegate

extension ImageRequest {
    @available(*, unavailable, renamed: "imageID")
    public var imageId: String? {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }

    @available(*, unavailable, message: "Removed in Nuke 14. Set the `userInfo` property on the request instead.")
    public init(url: URL?, processors: [any ImageProcessing] = [], priority: Priority = .normal, options: Options = [], userInfo: [UserInfoKey: any Sendable]?) {
        fatalError("Unavailable")
    }

    @available(*, unavailable, message: "Removed in Nuke 14. Set the `userInfo` property on the request instead.")
    public init(urlRequest: URLRequest, processors: [any ImageProcessing] = [], priority: Priority = .normal, options: Options = [], userInfo: [UserInfoKey: any Sendable]?) {
        fatalError("Unavailable")
    }

    @available(*, unavailable, message: "Removed in Nuke 14. Set the `userInfo` property on the request instead.")
    public init(id: String, data: @Sendable @escaping () async throws -> Data, processors: [any ImageProcessing] = [], priority: Priority = .normal, options: Options = [], userInfo: [UserInfoKey: any Sendable]?) {
        fatalError("Unavailable")
    }

    @available(*, unavailable, message: "Removed in Nuke 14. Set the `userInfo` property on the request instead.")
    public init(id: String, image: @Sendable @escaping () async throws -> ImageContainer, processors: [any ImageProcessing] = [], priority: Priority = .normal, options: Options = [], userInfo: [UserInfoKey: any Sendable]?) {
        fatalError("Unavailable")
    }
}

extension ImageRequest.UserInfoKey {
    @available(*, unavailable, message: "Removed in Nuke 14. Use `ImageRequest.imageID`.")
    public static let imageIdKey: ImageRequest.UserInfoKey = "github.com/kean/nuke/imageId"

    @available(*, unavailable, message: "Removed in Nuke 14. Use `ImageRequest.scale`.")
    public static let scaleKey: ImageRequest.UserInfoKey = "github.com/kean/nuke/scale"

    @available(*, unavailable, message: "Removed in Nuke 14. Use `ImageRequest.thumbnail`.")
    public static let thumbnailKey: ImageRequest.UserInfoKey = "github.com/kean/nuke/thumbnail"
}

extension ImagePipeline.Configuration {
    @available(*, unavailable, message: "Removed in Nuke 14. Automatic downscaling is gone; use `ImageRequest.ThumbnailOptions` per request.")
    public var maximumDecodedImageSize: Int? {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }

    @available(*, unavailable, message: "Removed in Nuke 14. The pipeline sends signposts while its diagnostics are on; see `isDiagnosticsEnabled` and `signpostLog`.")
    public static var isSignpostLoggingEnabled: Bool {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }
}

extension ImageDecodingContext {
    @available(*, unavailable, message: "Removed in Nuke 14. Automatic downscaling is gone; use `ImageRequest.ThumbnailOptions` per request.")
    public var maximumDecodedImageSize: Int? {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }
}

extension DataCache {
    @available(*, unavailable, message: "Removed in Nuke 14. The disk I/O runs on a private queue. To wait for it, use `await flush()`.")
    public var queue: DispatchQueue { fatalError("Unavailable") }

    @available(*, unavailable, message: "Removed in Nuke 14. Use `await flush()`, which writes everything that's staged.")
    public func flush(for key: String) { fatalError("Unavailable") }
}

extension ImageDecoding {
    // A decoder that still declares it compiles, and the pipeline ignores it.
    @available(*, unavailable, message: "Removed in Nuke 14. Every decode runs on `imageDecodingQueue`, so delete the property.")
    public var isAsynchronous: Bool { fatalError("Unavailable") }
}

extension ImagePipeline {
    @available(*, unavailable, message: "Removed in Nuke 14. Use `image(for:)` or `imageTask(with:)`. For progressive previews use `ImageTask.previews`.")
    nonisolated public func imagePublisher(with url: URL) -> Never { fatalError("Unavailable") }

    @available(*, unavailable, message: "Removed in Nuke 14. Use `image(for:)` or `imageTask(with:)`. For progressive previews use `ImageTask.previews`.")
    nonisolated public func imagePublisher(with request: ImageRequest) -> Never { fatalError("Unavailable") }
}

// MARK: - Removed in Nuke 12 and 13
//
// These are not for migrations. Most of the Swift that mentions Nuke was written
// against older versions, and that is the code people remember and models learned
// from. Without a stub, an old name fails with "no member", which says nothing
// about what to use instead.
//
// They have no removal date, because they don't show up in code completion or in
// the documentation. Limited to the names removed in Nuke 12 or 13 with at least
// 20 matches in the Swift code on GitHub.

@available(*, unavailable, message: "Removed in Nuke 12. Pass a `URL` or an `ImageRequest`.")
public typealias ImageRequestConvertible = ImageRequest

extension ImagePipeline.Configuration {
    @available(*, unavailable, message: "Removed in Nuke 13. The closure-based APIs call back on the main actor.")
    public var callbackQueue: DispatchQueue {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }

    @available(*, unavailable, message: "Removed in Nuke 13. `DataCache` schedules its own writes.")
    public var dataCachingQueue: TaskQueue {
        get { fatalError("Unavailable") }
        set { fatalError("Unavailable") }
    }
}

extension ImageTask {
    @available(*, unavailable, message: "Removed in Nuke 12. Use `status.progress.completed`, or observe `progress`.")
    public var completedUnitCount: Int64 { fatalError("Unavailable") }

    @available(*, unavailable, message: "Removed in Nuke 12. Use `status.progress.total`, or observe `progress`.")
    public var totalUnitCount: Int64 { fatalError("Unavailable") }
}

// MARK: - Soft-deprecated in Nuke 12.9

extension ImagePipeline {
    // MARK: - Loading Images (Closures)

    /// - warning: Soft-deprecated in Nuke 12.9.
    @discardableResult nonisolated public func loadImage(with url: URL, completion: @escaping @MainActor @Sendable (_ result: Result<ImageResponse, Error>) -> Void) -> ImageTask {
        _loadImage(with: ImageRequest(url: url), progress: nil, completion: completion)
    }

    /// - warning: Soft-deprecated in Nuke 12.9.
    @discardableResult nonisolated public func loadImage(with request: ImageRequest, completion: @escaping @MainActor @Sendable (_ result: Result<ImageResponse, Error>) -> Void) -> ImageTask {
        _loadImage(with: request, progress: nil, completion: completion)
    }

    /// - warning: Soft-deprecated in Nuke 12.9.
    @discardableResult nonisolated public func loadImage(with request: ImageRequest, progress: (@MainActor @Sendable (_ response: ImageResponse?, _ completed: Int64, _ total: Int64) -> Void)?, completion: @escaping @MainActor @Sendable (_ result: Result<ImageResponse, Error>) -> Void) -> ImageTask {
        _loadImage(with: request, progress: {
            progress?($0, $1.completed, $1.total)
        }, completion: completion)
    }

    nonisolated func _loadImage(
        with request: ImageRequest,
        isDataTask: Bool = false,
        progress: (@MainActor @Sendable (ImageResponse?, ImageTask.Progress) -> Void)?,
        completion: @escaping @MainActor @Sendable (Result<ImageResponse, Error>) -> Void
    ) -> ImageTask {
        let delivery = MainQueueEventDelivery { event, task in
            // The callback-based API guarantees that after cancellation no
            // events are called on the callback queue.
            guard !task.isCancelled else { return }
            switch event {
            case .progress(let value): progress?(nil, value)
            case .preview(let response): progress?(response, task.status.progress)
            case .finished(let result):
                completion(result)
            }
        }
        return makeStartedImageTask(with: request, isDataTask: isDataTask) { event, task in
            switch event {
            case .progress, .preview:
                // Without a progress handler, only the completion has anywhere to go.
                guard progress != nil else { return }
            case .finished:
                break
            }
            delivery.send(event, task: task)
        }
    }

    // MARK: - Loading Data (Closures)

    /// - warning: Soft-deprecated in Nuke 12.9.
    @discardableResult nonisolated public func loadData(with request: ImageRequest, completion: @escaping @MainActor @Sendable (Result<(data: Data, response: URLResponse?), Error>) -> Void) -> ImageTask {
        _loadImage(with: request, isDataTask: true, progress: nil) { result in
            let result = result.map { response in
                (data: response.container.data ?? Data(), response: response.urlResponse)
            }
            completion(result)
        }
    }

    /// - warning: Soft-deprecated in Nuke 12.9.
    @discardableResult nonisolated public func loadData(with request: ImageRequest, progress progressHandler: (@MainActor @Sendable (_ completed: Int64, _ total: Int64) -> Void)?, completion: @escaping @MainActor @Sendable (Result<(data: Data, response: URLResponse?), Error>) -> Void) -> ImageTask {
        _loadImage(with: request, isDataTask: true) { _, progress in
            progressHandler?(progress.completed, progress.total)
        } completion: { result in
            let result = result.map { response in
                (data: response.container.data ?? Data(), response: response.urlResponse)
            }
            completion(result)
        }
    }
}

// swiftlint:enable unused_setter_value
