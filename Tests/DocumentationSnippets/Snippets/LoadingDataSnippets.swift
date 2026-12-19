// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

// Snippets from `Documentation/Nuke.docc/Customization/LoadingData/loading-data.md`
// that aren't about a custom data loader.

import Foundation
import Nuke

// MARK: - Fallbacks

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

private func mirrorPipeline() {
    let pipeline = ImagePipeline(delegate: MirrorPipelineDelegate())
    _ = pipeline
}

private func placeholderFallback(placeholder: PlatformImage) -> ImageRequest? {
    return ImageRequest(id: "placeholder", image: { ImageContainer(image: placeholder) })
}

// MARK: - Low Data Mode

private func lowDataModeRequest() {
    var urlRequest = URLRequest(url: URL(string: "https://images.example.com/photo.jpeg")!)
    urlRequest.allowsConstrainedNetworkAccess = false
    let request = ImageRequest(urlRequest: urlRequest)
    _ = request
}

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
