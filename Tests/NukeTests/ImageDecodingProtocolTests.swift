// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
@_spi(AsyncImageDecoding) @testable import Nuke

/// Covers the ``ImageDecoding`` defaults and the step that turns a decoding
/// context into an ``ImageResponse`` – the one the pipeline takes for every
/// decoder, built-in or not.
@Suite(.timeLimit(.minutes(5)))
struct ImageDecodingProtocolTests {

    // MARK: Defaults

    @Test func aDecoderThatOnlyDecodesHasNoPreviews() {
        let decoder = ProtocolDefaultsDecoder()

        #expect(decoder.decodePartiallyDownloadedData(Test.data) == nil)
    }

    @Test func contextDefaults() {
        let context = ImageDecodingContext(request: Test.request, data: Test.data)

        #expect(context.data == Test.data)
        #expect(context.isCompleted)
        #expect(context.urlResponse == nil)
        #expect(context.cacheType == nil)
        #expect(context.previewPolicy == .incremental)
        #expect(context.isAnimatedImageParsingEnabled)
    }

    @Test func errorDescriptions() {
        #expect(ImageDecodingError.unknown.description == "Unknown")
        #expect(ImageDecodingError.synchronousDecodingUnsupported.description == "Synchronous decoding is not supported")
    }

    // MARK: Decoding a Context

    @Test func completedContextProducesAResponseWithTheContextMetadata() throws {
        // Given
        let context = ImageDecodingContext(
            request: Test.request,
            data: Test.data,
            isCompleted: true,
            urlResponse: Test.urlResponse,
            cacheType: .disk
        )

        // When
        let response = try ImageDecoders.Default().decode(context)

        // Then
        #expect(response.container.type == .jpeg)
        #expect(!response.container.isPreview)
        #expect(response.request.url == Test.url)
        #expect(response.urlResponse === Test.urlResponse)
        #expect(response.cacheType == .disk)
        #expect(response.image.sizeInPixels == CGSize(width: 640, height: 480))
    }

    @Test func completedContextNeverAsksForAPreview() throws {
        let decoder = MockScriptedDecoder()

        let response = try decoder.decode(ImageDecodingContext(request: Test.request, data: Test.data, isCompleted: true))

        #expect(!response.container.isPreview)
        #expect(decoder.finalDecodeCount == 1)
        #expect(decoder.partialDecodeCount == 0)
    }

    @Test func incompleteContextProducesAPreviewResponse() throws {
        let data = Test.data(name: "progressive", extension: "jpeg")
        let context = ImageDecodingContext(request: Test.request, data: data[0..<5000], isCompleted: false)

        let response = try ImageDecoders.Default().decode(context)

        #expect(response.container.isPreview)
        #expect(response.container.userInfo[.scanNumberKey] as? Int == 1)
    }

    @Test func incompleteContextWithNoPreviewThrowsWithoutDecodingTheData() {
        // The partial data must never reach `decode(_:)`: a decoder that can
        // read a truncated file would hand back a final image that isn't one.
        let decoder = MockScriptedDecoder(failingPartialDecodes: [1])

        #expect(throws: ImageDecodingError.unknown) {
            try decoder.decode(ImageDecodingContext(request: Test.request, data: Test.data, isCompleted: false))
        }
        #expect(decoder.partialDecodeCount == 1)
        #expect(decoder.finalDecodeCount == 0)
    }

    @Test func errorsThrownByTheDecoderPropagateUnchanged() {
        #expect(throws: MockError(description: "decoder-failed")) {
            try MockFailingDecoder().decode(ImageDecodingContext(request: Test.request, data: Test.data))
        }
    }

    // MARK: Async Decoders

    @Test func asyncDecoderDecodesACompletedContext() async throws {
        let context = ImageDecodingContext(request: Test.request, data: Test.data, urlResponse: Test.urlResponse, cacheType: .memory)

        let response = try await MockAsyncDecoder().decode(context)

        #expect(!response.container.isPreview)
        #expect(response.urlResponse === Test.urlResponse)
        #expect(response.cacheType == .memory)
    }

    @Test func asyncDecoderProducesAPreviewForAnIncompleteContext() async throws {
        let decoder = MockAsyncDecoder(decodePreview: { _ in ImageContainer(image: PlatformImage(), isPreview: true) })

        let response = try await decoder.decode(ImageDecodingContext(request: Test.request, data: Test.data, isCompleted: false))

        #expect(response.container.isPreview)
    }

    @Test func asyncDecoderThrowsForAnIncompleteContextWithNoPreview() async {
        let decoder = MockAsyncDecoder()

        await #expect(throws: ImageDecodingError.unknown) {
            try await decoder.decode(ImageDecodingContext(request: Test.request, data: Test.data, isCompleted: false))
        }
    }

    // MARK: Decompression

    @Test func fullSizeImagesAndPreviewsAreMarkedForDecompression() throws {
        // A thumbnail comes out of Image I/O already decoded, so decompressing
        // it is wasted work. A preview is decoded when it's drawn, and again
        // each time, because Image I/O doesn't keep the bitmap of an image it
        // decoded from partial data.
        let progressive = Test.data(name: "progressive", extension: "jpeg")
        var thumbnailRequest = Test.request
        thumbnailRequest.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: 64)

        let final = try ImageDecoders.Default().decode(ImageDecodingContext(request: Test.request, data: Test.data))
        let preview = try ImageDecoders.Default().decode(ImageDecodingContext(request: Test.request, data: progressive[0..<5000], isCompleted: false))
        let thumbnailContext = ImageDecodingContext(request: thumbnailRequest, data: Test.data)
        let thumbnail = try #require(ImageDecoders.Default(context: thumbnailContext)).decode(thumbnailContext)

        #expect(preview.isPreview)
        #expect(ImageDecompression.isDecompressionNeeded(for: final.image) == true)
        #expect(ImageDecompression.isDecompressionNeeded(for: preview.image) == true)
        #expect(ImageDecompression.isDecompressionNeeded(for: thumbnail.image) == nil)
    }

    @Test func previewsMadeFromThumbnailsAreNotMarkedForDecompression() throws {
        // Image I/O returns a thumbnail decoded, the embedded one that the
        // thumbnail policy shows as well as the one the incremental policy
        // falls back to while it can't read the dimensions yet.
        let progressive = Test.data(name: "progressive", extension: "jpeg")
        let tricky = Test.data(name: "tricky_progressive", extension: "jpeg")
        func preview(of data: Data, policy: ImagePipeline.PreviewPolicy) throws -> ImageResponse {
            let context = ImageDecodingContext(request: Test.request, data: data, isCompleted: false, previewPolicy: policy)
            return try #require(ImageDecoders.Default(context: context)).decode(context)
        }

        let thumbnail = try preview(of: progressive[0..<2000], policy: .thumbnail)
        let fallback = try preview(of: tricky[0..<7300], policy: .incremental)

        for response in [thumbnail, fallback] {
            #expect(response.container.isPreview)
            #expect(response.image.cgImage?.utType == nil)
            #expect(ImageDecompression.isDecompressionNeeded(for: response.image) == false)
        }
    }
}

// MARK: - Helpers

/// Implements the one requirement a decoder can't do without.
private struct ProtocolDefaultsDecoder: ImageDecoding {
    func decode(_ data: Data) throws -> ImageContainer {
        ImageContainer(image: PlatformImage())
    }
}
