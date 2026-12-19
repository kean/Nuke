# Loading Data

Learn how pipeline loads data.

## Overview

``DataLoader`` uses [`URLSession`](https://developer.apple.com/reference/foundation/nsurlsession) to load image data. The data is cached on disk using [`URLCache`](https://developer.apple.com/reference/foundation/urlcache), which by default is initialized with a memory capacity of 0 MB (the pipeline only stores processed images in memory) and a disk capacity of 150 MB.

> Tip: See [Image Caching](https://kean.blog/post/image-caching) to learn more about HTTP cache. To learn more about caching and how to configure it, see <doc:caching>.

The `URLSession` class natively supports the following URL schemes: `data`, `file`, `ftp`, `http`, and `https`.

The default ``DataLoader`` works great for most situations, but if you need to provide a custom networking layer, you can use a ``DataLoading`` protocol. See also, [Alamofire Plugin](https://github.com/kean/Nuke-Alamofire-Plugin).

## Intercepting Requests

To modify a URL request just before it is sent — for example, to inject authentication tokens or sign requests — implement ``ImagePipeline/Delegate-swift.protocol/willLoadData(for:urlRequest:pipeline:)`` in your pipeline delegate:

```swift
final class AuthenticatedPipelineDelegate: Sendable {}

extension AuthenticatedPipelineDelegate: ImagePipeline.Delegate {
    func willLoadData(
        for request: ImageRequest,
        urlRequest: URLRequest,
        pipeline: ImagePipeline
    ) async throws -> URLRequest {
        var urlRequest = urlRequest
        let token = try await TokenStore.shared.validToken() // async, throws on failure
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return urlRequest
    }
}

let pipeline = ImagePipeline(delegate: AuthenticatedPipelineDelegate()) {
    // ...
}
```

The method is called on every URL-based request, after resumable data headers are applied but before the request is passed to ``DataLoading``. Throwing an error cancels the request and surfaces the error as ``ImagePipeline/Error/dataLoadingFailed(error:)``. The hook is not called for requests that use a custom data fetch closure or that target local file resources.

## Monitoring Network Requests

The pipeline can be used with [Pulse](https://github.com/kean/Pulse) for monitoring network traffic.

```swift
(ImagePipeline.shared.configuration.dataLoader as? DataLoader)?.delegate = URLSessionProxyDelegate()
```

The same ``DataLoader/delegate`` can be used for modifying data loader behavior, e.g. for handling authentication requests and other aspects of data loading. 

```swift
// The delegate is retained by the `DataLoader`.
(ImagePipeline.shared.configuration.dataLoader as? DataLoader)?.delegate = YourDelegate()

final class YourDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Handle authentication challenge...
    }
}
```

``DataLoader`` sends every authentication challenge to the task-level method, as in this example, server trust and client certificate challenges included. It never calls the session-level `urlSession(_:didReceive:completionHandler:)`, so implement certificate pinning in the task-level method.

## Resumable Downloads

If the data task is terminated when the image is partially loaded (either because of a failure or a cancellation), the next load will resume where the previous one left off. Resumable downloads require the server to support [HTTP Range Requests](https://developer.mozilla.org/en-US/docs/Web/HTTP/Range_requests). Both validators are supported: `ETag` and `Last-Modified`. Resumable downloads are enabled by default. You can learn more in ["Resumable Downloads"](https://kean.blog/post/resumable-downloads).

## Fallbacks

To load an image from somewhere else when its own load fails, such as a mirror, or a placeholder that ships with the app, implement ``ImagePipeline/Delegate-swift.protocol/fallbackRequest(for:pipeline:)`` in your pipeline delegate:

```swift
final class MirrorPipelineDelegate: Sendable {}

extension MirrorPipelineDelegate: ImagePipeline.Delegate {
    func fallbackRequest(
        for context: ImagePipeline.FallbackContext,
        pipeline: ImagePipeline
    ) async -> ImageRequest? {
        guard context.fallbackCount == 0,
              let url = context.request.url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == "cdn.example.com" else {
            return nil
        }
        components.host = "mirror.example.com"
        return context.makeRequest(url: components.url)
    }
}

let pipeline = ImagePipeline(delegate: MirrorPipelineDelegate())
```

``ImagePipeline/FallbackContext/makeRequest(url:)`` loads the URL with the processors, the thumbnail, the scale, and the options of the task's request. To load something else, such as a placeholder without the processors, return any request:

```swift
return ImageRequest(id: "placeholder", image: { ImageContainer(image: placeholder) })
```

The pipeline asks when a load fails in a way that another request could avoid: the data couldn't be loaded, came back empty or larger than ``ImagePipeline/Configuration-swift.struct/maximumResponseDataSize``, or couldn't be decoded. A missing entry with ``ImageRequest/Options-swift.struct/returnCacheDataDontLoad``, a processor that failed, and a cancellation aren't a reason to ask. If the fallback fails too, the pipeline asks again, with ``ImagePipeline/FallbackContext/fallbackCount`` one higher, until the delegate returns `nil`, and the task fails with the error of its own request.

A fallback is a load of its own, with its own entries in the caches, so a passing failure can't leave a mirror's image, or a placeholder, in the place of the real one: every load tries the task's request again, and finds the fallback in the caches when it needs it. It also means that a server that's down makes every load wait for it to fail first. ``ImageTask/request`` stays the same, and ``ImageResponse/request`` says what was loaded.

Tasks that load the same image share its load, and when it fails, each asks for a fallback of its own. To see that a task fell back and why, enable ``ImagePipeline/Configuration-swift.struct/isDiagnosticsEnabled`` and read ``ImageTask/Metrics/fallbacks``.

## Low Data Mode

To load a smaller image when the user turned on Low Data Mode, send the request with `allowsConstrainedNetworkAccess` set to `false`, so that the system fails it before it uses any data:

```swift
var urlRequest = URLRequest(url: URL(string: "https://images.example.com/photo.jpeg")!)
urlRequest.allowsConstrainedNetworkAccess = false
let request = ImageRequest(urlRequest: urlRequest)
```

Then fall back to the smaller image when ``ImagePipeline/Error/isConstrainedNetworkFailure`` says that's why the request failed:

```swift
final class LowDataPipelineDelegate: Sendable {}

extension LowDataPipelineDelegate: ImagePipeline.Delegate {
    func fallbackRequest(
        for context: ImagePipeline.FallbackContext,
        pipeline: ImagePipeline
    ) async -> ImageRequest? {
        guard context.error.isConstrainedNetworkFailure, let url = context.failedRequest.url else {
            return nil
        }
        return context.makeRequest(url: url.appending(queryItems: [URLQueryItem(name: "w", value: "320")]))
    }
}
```

Only the request of the full image is kept off the network: ``ImagePipeline/FallbackContext/makeRequest(url:)`` makes a request of its own, which leaves the flag at `true`. The full image is still shown if it's in the caches of the pipeline, since reading it takes no data.

## Custom Networking Layer

If you'd like to use some other networking library or custom code, implement the ``DataLoading`` protocol.

### The DataLoading Protocol Contract

``DataLoading`` has a single method:

```swift
func loadData(
    with request: URLRequest,
    didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    completion: @escaping @Sendable (Error?) -> Void
) -> any Cancellable
```

**Threading:** `didReceiveData` and `completion` can be called on any thread.

**Incremental delivery:** Call `didReceiveData` each time a new chunk arrives. The pipeline uses these chunks for progressive decoding. Each call must include a `URLResponse` — pass the response you received from the first chunk onward.

**Completion:** Call `completion` exactly once when the load finishes. Pass `nil` on success, or an `Error` on failure. Do not call `didReceiveData` after calling `completion`.

**Cancellation:** Return a `Cancellable` whose `cancel()` method stops the underlying task and ensures neither `didReceiveData` nor `completion` are called after cancellation.

### Alamofire Example

An [Alamofire plugin](https://github.com/kean/Nuke-Alamofire-Plugin) is available, but here is how a minimal implementation looks to illustrate the protocol contract:

```swift
/// Implements data loading using Alamofire framework.
public final class AlamofireDataLoader: Nuke.DataLoading {
    public let session: Alamofire.Session

    /// Initializes the receiver with a given Alamofire.SessionManager.
    /// - parameter session: Alamofire.Session.default by default.
    public init(session: Alamofire.Session = Alamofire.Session.default) {
        self.session = session
    }

    // MARK: DataLoading

    /// Loads data using Alamofire.SessionManager.
    public func loadData(
        with request: URLRequest,
        didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> any Cancellable {
        let task = self.session.streamRequest(request)
        task.responseStream { [weak task] stream in
            switch stream.event {
            case let .stream(result):
                switch result {
                case let .success(data):
                    if let response = task?.response {
                        didReceiveData(data, response)
                    }
                }
            case let .complete(response):
                completion(response.error)
            }
        }
        .resume()
        return AlamofireTask(request: task)
    }
}

private struct AlamofireTask: Nuke.Cancellable {
    let request: Alamofire.Request

    func cancel() {
        request.cancel()
    }
}
```

## Topics

### Data Loader

- ``DataLoading``
- ``DataLoader``

### Fallbacks

- ``ImagePipeline/Delegate-swift.protocol/fallbackRequest(for:pipeline:)``
- ``ImagePipeline/FallbackContext``
- ``ImagePipeline/Error/isConstrainedNetworkFailure``
