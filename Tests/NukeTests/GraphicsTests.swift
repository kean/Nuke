// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import Nuke

#if !os(macOS)
import UIKit
#else
import AppKit
#endif

/// Tests for the internal drawing primitives shared by the image processors.
/// The processors that use them (``ImageProcessors/Circle``,
/// ``ImageProcessors/RoundedCorners``) are unavailable on macOS, so these
/// exercise the underlying code paths directly on every platform.
@Suite(.timeLimit(.minutes(5)))
struct GraphicsTests {

    // MARK: - Cropping to Square

    @Test func croppingToSquareCropsTheLongerSide() throws {
        // Given a 640x480 image
        let input = Test.image

        // When
        let output = try #require(input.processed.byCroppingToSquare())

        // Then it is cropped to the shorter side
        #expect(output.sizeInPixels == CGSize(width: 480, height: 480))
    }

    @Test func croppingToSquareReturnsTheInputWhenAlreadySquare() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 40)

        // When
        let output = try #require(input.processed.byCroppingToSquare())

        // Then the input is returned as is (no redrawing)
        #expect(output === input)
    }

    @Test func croppingToSquareCropsTheTallerSide() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 100)

        // When
        let output = try #require(input.processed.byCroppingToSquare())

        // Then
        #expect(output.sizeInPixels == CGSize(width: 40, height: 40))
    }

    // MARK: - Drawing in Circle

    @Test func drawingInCircleProducesASquareWithTransparentCorners() throws {
        // Given a non-square image
        let input = Test.rgbImage(width: 100, height: 60)

        // When
        let output = try #require(input.processed.byDrawingInCircle(border: nil))

        // Then the image is cropped to a square and the corners are cut off
        #expect(output.sizeInPixels == CGSize(width: 60, height: 60))
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.alpha(atX: 0, y: 0) == 0)
        #expect(pixels.alpha(atX: 59, y: 59) == 0)
        #expect(pixels.alpha(atX: 30, y: 30) == 255)
    }

    @Test func drawingInCircleWithBorder() throws {
        // Given
        let input = Test.rgbImage(width: 60, height: 60)
        let border = ImageProcessingOptions.Border(color: .red, width: 4, unit: .pixels)

        // When
        let output = try #require(input.processed.byDrawingInCircle(border: border))

        // Then the size is preserved and the corners are still cut off
        #expect(output.sizeInPixels == CGSize(width: 60, height: 60))
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.alpha(atX: 0, y: 0) == 0)
        #expect(pixels.alpha(atX: 30, y: 30) == 255)
        // ...and the border is as wide as requested where the circle touches the edge
        #expect((0..<4).allSatisfy { pixels.red(atX: 30, y: $0) > 200 })
        #expect(pixels.red(atX: 30, y: 4) < 50)
    }

    // MARK: - Rounded Corners

    @Test func addingRoundedCornersPreservesSizeAndCutsTheCorners() throws {
        // Given
        let input = Test.rgbImage(width: 60, height: 60)

        // When
        let output = try #require(input.processed.byAddingRoundedCorners(radius: 20))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 60, height: 60))
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.alpha(atX: 0, y: 0) == 0)
        #expect(pixels.alpha(atX: 30, y: 30) == 255)
    }

    @Test func addingRoundedCornersWithBorderDrawsTheBorder() throws {
        // Given an image with no red in it
        let input = Test.rgbImage(width: 60, height: 60, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let border = ImageProcessingOptions.Border(color: .red, width: 6, unit: .pixels)

        // When
        let output = try #require(input.processed.byAddingRoundedCorners(radius: 4, border: border))

        // Then the border is stroked along the edge, as wide as requested
        // (the stroke is centered on the clip, so only its inner half shows)
        let pixels = try #require(RGBABitmap(image: output))
        let column = (0..<8).map { pixels.red(atX: 30, y: $0) }
        #expect(column.prefix(6).allSatisfy { $0 > 200 }, "\(column)")
        #expect(column.suffix(2).allSatisfy { $0 < 50 }, "\(column)")
        // ...and the center is left untouched
        #expect(pixels.red(atX: 30, y: 30) < 100)
    }

    /// A one-pixel border is a solid line, not half a pixel blended with the
    /// image.
    @Test func addingRoundedCornersWithOnePixelBorder() throws {
        // Given
        let input = Test.rgbImage(width: 60, height: 60, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let border = ImageProcessingOptions.Border(color: .red, width: 1, unit: .pixels)

        // When
        let output = try #require(input.processed.byAddingRoundedCorners(radius: 4, border: border))

        // Then
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.red(atX: 30, y: 0) > 200)
        #expect(pixels.red(atX: 30, y: 1) < 50)
        #expect(pixels.red(atX: 0, y: 30) > 200)
        #expect(pixels.red(atX: 1, y: 30) < 50)
    }

    /// Rounding the corners requires an alpha channel, which the monochrome
    /// color space of the input doesn't have. The context creation is expected
    /// to recover instead of returning `nil`.
    ///
    /// - seealso: https://github.com/kean/Nuke/issues/35
    @Test func addingRoundedCornersToGrayscaleImage() throws {
        // Given
        let input = Test.grayscaleImage(width: 40, height: 40)

        // When
        let output = try #require(input.processed.byAddingRoundedCorners(radius: 10))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 40, height: 40))
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.alpha(atX: 0, y: 0) == 0)
        #expect(pixels.alpha(atX: 20, y: 20) == 255)
    }

    // MARK: - Drawing in Canvas

    @Test func drawingInCanvasWithSize() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 40)

        // When
        let output = try #require(input.draw(inCanvasWithSize: CGSize(width: 20, height: 30)))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 20, height: 30))
    }

    @Test func drawingInCanvasWithDrawRect() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 40, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))

        // When the image is drawn into one quadrant of a larger canvas
        let output = try #require(input.draw(
            inCanvasWithSize: CGSize(width: 80, height: 80),
            drawRect: CGRect(x: 40, y: 40, width: 40, height: 40)
        ))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 80, height: 80))
        let pixels = try #require(RGBABitmap(image: output))
        #expect(pixels.red(atX: 60, y: 20) > 200) // The image was drawn here
        #expect(pixels.red(atX: 5, y: 5) == 0) // ...and nothing here
    }

    // MARK: - Resizing

    @Test func resizingDoesNotUpscaleByDefault() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 40)

        // When
        let output = try #require(input.processed.byResizing(
            to: CGSize(width: 100, height: 100),
            contentMode: .aspectFill,
            upscale: false
        ))

        // Then the input is returned as is
        #expect(output === input)
    }

    @Test func resizingUpscalesWhenRequested() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 40)

        // When
        let output = try #require(input.processed.byResizing(
            to: CGSize(width: 100, height: 100),
            contentMode: .aspectFill,
            upscale: true
        ))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 100, height: 100))
    }

    @Test func resizingAndCroppingUpscalesWhenRequested() throws {
        // Given
        let input = Test.rgbImage(width: 40, height: 20)

        // When
        let output = try #require(input.processed.byResizingAndCropping(to: CGSize(width: 100, height: 100), upscale: true))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 100, height: 100))
    }

    /// A side that scales below half a pixel is drawn at one pixel instead of
    /// the drawing failing.
    @Test func resizingThinImageProducesOnePixelStrip() throws {
        // Given a 1000x2 image
        let input = Test.rgbImage(width: 1000, height: 2)

        // When
        let output = try #require(input.processed.byResizing(
            to: CGSize(width: 100, height: 100),
            contentMode: .aspectFit,
            upscale: false
        ))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 100, height: 1))
    }

    @Test func resizingAndCroppingToThinTargetWithoutUpscalingProducesOnePixelStrip() throws {
        // Given a 10x10 image and a target whose height, at the native
        // resolution of the image, is below half a pixel
        let input = Test.rgbImage(width: 10, height: 10)

        // When
        let output = try #require(input.processed.byResizingAndCropping(to: CGSize(width: 1000, height: 1), upscale: false))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 10, height: 1))
    }

    // MARK: - Invalid Target Sizes

    /// The target sizes come straight from the user and converting a non-finite
    /// `CGFloat` to an `Int` traps, so the invalid sizes have to be rejected
    /// before the context is created.
    @Test(arguments: [
        CGSize(width: CGFloat.nan, height: CGFloat.nan),
        CGSize(width: 40, height: CGFloat.nan),
        CGSize(width: CGFloat.nan, height: 40),
        CGSize(width: CGFloat.infinity, height: CGFloat.infinity),
        CGSize(width: 40, height: CGFloat.infinity),
        CGSize(width: -CGFloat.infinity, height: -CGFloat.infinity),
        CGSize(width: 0, height: 0),
        CGSize(width: -40, height: -40)
    ])
    func drawingPrimitivesReturnNilForInvalidTargetSizes(targetSize: CGSize) {
        // Given
        let input = Test.rgbImage(width: 40, height: 40)

        // Then every drawing primitive bails out instead of crashing
        #expect(input.draw(inCanvasWithSize: targetSize) == nil)
        #expect(input.processed.byResizing(to: targetSize, contentMode: .aspectFill, upscale: false) == nil)
        #expect(input.processed.byResizing(to: targetSize, contentMode: .aspectFill, upscale: true) == nil)
        #expect(input.processed.byResizing(to: targetSize, contentMode: .aspectFit, upscale: false) == nil)
        #expect(input.processed.byResizing(to: targetSize, contentMode: .aspectFit, upscale: true) == nil)
        #expect(input.processed.byResizingAndCropping(to: targetSize, upscale: false) == nil)
        #expect(input.processed.byResizingAndCropping(to: targetSize, upscale: true) == nil)
    }

    @Test func drawingReturnsNilForFiniteButOutOfRangeTargetSize() {
        // Given a size that is finite but is way out of the `Int` range
        let input = Test.rgbImage(width: 40, height: 40)
        let targetSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        // Then
        #expect(input.draw(inCanvasWithSize: targetSize) == nil)
        #expect(input.processed.byResizing(to: targetSize, contentMode: .aspectFill, upscale: true) == nil)
        #expect(input.processed.byResizingAndCropping(to: targetSize, upscale: true) == nil)
    }

    // MARK: - Images Without a Backing CGImage

    @Test func drawingPrimitivesReturnNilForImagesWithoutCGImage() {
        // Given an image with no backing `CGImage`
        let input = PlatformImage()
        #expect(input.cgImage == nil)

        // Then every drawing primitive bails out instead of crashing
        #expect(input.processed.byCroppingToSquare() == nil)
        #expect(input.processed.byDrawingInCircle(border: nil) == nil)
        #expect(input.processed.byAddingRoundedCorners(radius: 10) == nil)
        #expect(input.draw(inCanvasWithSize: CGSize(width: 10, height: 10)) == nil)
        #expect(input.processed.byResizing(to: CGSize(width: 10, height: 10), contentMode: .aspectFill, upscale: true) == nil)
        #expect(input.processed.byResizingAndCropping(to: CGSize(width: 10, height: 10), upscale: true) == nil)
        #expect(input.decompressed(isUsingPrepareForDisplay: false) == nil)
    }

    // MARK: - Pixel Dimensions

    @Test(arguments: [
        (CGFloat(1), 1),
        (1.9, 1),
        (640, 640),
        (1_073_741_824, 1_073_741_824)
    ])
    func pixelDimensionOfValidValue(value: CGFloat, expected: Int) {
        #expect(value.pixelDimension == expected)
    }

    /// Anything under a pixel is too small to draw in, and the upper bound
    /// keeps the conversion in range on 32-bit platforms.
    @Test(arguments: [CGFloat(0.999), 0, -1, 1_073_741_825, .nan, .infinity, -.infinity])
    func pixelDimensionOfInvalidValue(value: CGFloat) {
        #expect(value.pixelDimension == nil)
    }

    // MARK: - Orientation

    @Test(arguments: [
        (CGImagePropertyOrientation.up, false),
        (.upMirrored, false),
        (.down, false),
        (.downMirrored, false),
        (.left, true),
        (.leftMirrored, true),
        (.right, true),
        (.rightMirrored, true)
    ])
    func sizeIsRotatedForTheOrientationsThatTurnTheImageOnItsSide(orientation: CGImagePropertyOrientation, isRotated: Bool) {
        let size = CGSize(width: 40, height: 30)
        #expect(size.rotatedForOrientation(orientation) == (isRotated ? CGSize(width: 30, height: 40) : size))
    }

#if canImport(UIKit)
    @Test(arguments: [
        UIImage.Orientation.up, .upMirrored, .down, .downMirrored,
        .left, .leftMirrored, .right, .rightMirrored
    ])
    func orientationSurvivesTheRoundTripThroughImageIO(orientation: UIImage.Orientation) {
        #expect(UIImage.Orientation(CGImagePropertyOrientation(orientation)) == orientation)
    }

    @Test func orientationsMapToTheirImageIOCounterparts() {
        #expect(CGImagePropertyOrientation(UIImage.Orientation.up) == .up)
        #expect(CGImagePropertyOrientation(UIImage.Orientation.right) == .right)
        #expect(CGImagePropertyOrientation(UIImage.Orientation.leftMirrored) == .leftMirrored)
        #expect(UIImage.Orientation(CGImagePropertyOrientation.down) == .down)
    }
#endif

    @Test func drawingWithOrientationReturnsNilForInvalidSize() throws {
        // Given
        let cgImage = try #require(Test.rgbImage(width: 40, height: 30).cgImage)

        // Then
        #expect(cgImage.drawn(inCanvasWithSize: .zero, orientation: .up) == nil)
        #expect(cgImage.drawn(inCanvasWithSize: CGSize(width: CGFloat.nan, height: 30), orientation: .right) == nil)
    }

#if os(iOS) || os(tvOS) || os(visionOS)
    // MARK: - Screen Scale

    /// Points are the default unit of the processors and the thumbnails. On
    /// visionOS, a constant scale of 1 made every image half the resolution
    /// of the window it is shown in.
    @MainActor
    @Test func pointsAreConvertedWithTheDisplayScale() throws {
        // Given
        let displayScale = UITraitCollection.current.displayScale
        try #require(displayScale > 0)
        #expect(Screen.scale == displayScale)

        // When
        let processor = ImageProcessors.Resize(size: CGSize(width: 100, height: 100), contentMode: .aspectFit)
        let output = try #require(processor.process(Test.image))

        // Then
        #expect(output.sizeInPixels == CGSize(width: 100 * displayScale, height: 75 * displayScale))
    }
#endif

#if os(macOS)
    // MARK: - Point Size (AppKit)

    /// `NSImage(data:)` sizes an image by its DPI, and an image can have a
    /// `@2x` representation, so the point size of the output has to keep the
    /// points-per-pixel ratio of the input, the way `UIImage.scale` is kept.
    @Test(arguments: [
        (0, "GaussianBlur"),
        (1, "CoreImageFilter"),
        (2, "RoundedCorners"),
        (3, "Circle"),
        (4, "Decompression"),
        (5, "Flip"),
        (6, "Rotate"),
        (7, "Tint")
    ])
    func processingPreservesThePointSizeOfHighDPIImage(index: Int, name: String) throws {
        // Given a 40x40px image with a size of 20x20pt
        let cgImage = try #require(Test.rgbImage(width: 40, height: 40).cgImage)
        let input = NSImage(cgImage: cgImage, size: NSSize(width: 20, height: 20))
        let process: (NSImage) -> NSImage? = [
            ImageProcessors.GaussianBlur(radius: 2).process,
            ImageProcessors.CoreImageFilter(name: "CISepiaTone").process,
            { $0.processed.byAddingRoundedCorners(radius: 4) },
            { $0.processed.byDrawingInCircle(border: nil) },
            { $0.decompressed(isUsingPrepareForDisplay: false) },
            ImageProcessors.Flip(.horizontal).process,
            ImageProcessors.Rotate(degrees: 90).process,
            ImageProcessors.Tint(color: .red).process
        ][index]

        // When
        let output = try #require(process(input), "Failed to process: \(name)")

        // Then the pixels are the same and so are the points
        #expect(output.sizeInPixels == CGSize(width: 40, height: 40))
        #expect(output.size == CGSize(width: 20, height: 20))
    }

    @Test func resizingScalesThePointSizeOfHighDPIImage() throws {
        // Given a 40x40px image with a size of 20x20pt
        let cgImage = try #require(Test.rgbImage(width: 40, height: 40).cgImage)
        let input = NSImage(cgImage: cgImage, size: NSSize(width: 20, height: 20))

        // When
        let output = try #require(input.processed.byResizing(to: CGSize(width: 20, height: 20), contentMode: .aspectFill, upscale: false))

        // Then the point size is scaled along with the pixels
        #expect(output.sizeInPixels == CGSize(width: 20, height: 20))
        #expect(output.size == CGSize(width: 10, height: 10))
    }

    @Test func croppingScalesThePointSizeOfHighDPIImage() throws {
        // Given a 40x40px image with a size of 20x20pt
        let cgImage = try #require(Test.rgbImage(width: 40, height: 40).cgImage)
        let input = NSImage(cgImage: cgImage, size: NSSize(width: 20, height: 20))

        // When
        let output = try #require(ImageProcessors.Crop(rect: CGRect(x: 0, y: 0, width: 20, height: 10), unit: .pixels).process(input))

        // Then the point size is cropped along with the pixels
        #expect(output.sizeInPixels == CGSize(width: 20, height: 10))
        #expect(output.size == CGSize(width: 10, height: 5))
    }

    @Test func processingPreservesThePointSizeOfDecodedHighDPIImage() throws {
        // Given a 40x40px PNG saved at 144 DPI, which is what a Retina Mac
        // writes for a screenshot, decoded by the default decoder
        let data = try makePNG(width: 40, height: 40, dpi: 144)
        let input = try ImageDecoders.Default().decode(data).image
        #expect(input.size == CGSize(width: 20, height: 20))

        // When
        let output = try #require(ImageProcessors.GaussianBlur(radius: 2).process(input))

        // Then
        #expect(output.size == input.size)
    }

    @Test func processingKeepsThePixelSizeOfImageWithoutPointSize() throws {
        // Given an image with no point size
        let cgImage = try #require(Test.rgbImage(width: 40, height: 40).cgImage)
        let input = NSImage(cgImage: cgImage, size: .zero)

        // When
        let output = try #require(input.processed.byAddingRoundedCorners(radius: 4))

        // Then one point per pixel
        #expect(output.size == CGSize(width: 40, height: 40))
    }

    private func makePNG(width: Int, height: Int, dpi: Int) throws -> Data {
        let cgImage = try #require(Test.rgbImage(width: width, height: height).cgImage)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, AssetType.png.rawValue as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
#endif

    // MARK: - Pixel Formats

    /// The canvas always has 8 bits per component, and Core Graphics has no
    /// such context for some of the source color spaces, so the drawing has to
    /// fall back to RGB instead of failing.
    ///
    /// - seealso: https://github.com/kean/Nuke/issues/35
    /// - seealso: https://github.com/kean/Nuke/issues/57
    @Test(arguments: GraphicsSourceFormat.allCases)
    func drawingImagesInOtherPixelFormats(format: GraphicsSourceFormat) throws {
        // Given
        let input = try #require(format.makeImage(width: 40, height: 30))

        // When
        let output = try #require(input.draw(inCanvasWithSize: CGSize(width: 20, height: 15)))

        // Then
        let cgImage = try #require(output.cgImage)
        #expect(cgImage.width == 20)
        #expect(cgImage.height == 15)
        #expect(cgImage.colorSpace?.model == format.expectedModel)
        #expect(cgImage.bitsPerComponent == 8)
        #expect(cgImage.isOpaque)
    }

    /// Core Graphics logs every context it refuses, so the color spaces it
    /// can't draw into at 8 bits per component aren't tried first: each
    /// image in one of them would log an error every time it's decompressed
    /// or processed.
    @Test(.enabled(if: isOwnLogReadable), arguments: GraphicsSourceFormat.allCases)
    func drawingImagesInOtherPixelFormatsLogsNothing(format: GraphicsSourceFormat) throws {
        // Given
        let input = try #require(format.makeImage(width: 40, height: 30))

        // When
        let messages = try loggedMessages(containing: "CGBitmapContext") {
            #expect(input.draw(inCanvasWithSize: CGSize(width: 20, height: 15)) != nil)
        }

        // Then
        #expect(messages.isEmpty, "\(messages)")
    }

    /// The processors that pick a color space of their own for the canvas.
    @Test(.enabled(if: isOwnLogReadable), arguments: GraphicsSourceFormat.allCases)
    func processingImagesInOtherPixelFormatsLogsNothing(format: GraphicsSourceFormat) throws {
        // Given
        let input = try #require(format.makeImage(width: 40, height: 30))

        // When
        let messages = try loggedMessages(containing: "CGBitmapContext") {
            #expect(input.processed.byTinting(with: .red) != nil)
            #expect(input.processed.byAddingRoundedCorners(radius: 4) != nil)
#if os(iOS) || os(tvOS) || os(macOS) || os(visionOS)
            #expect(ImageProcessors.GaussianBlur(radius: 2).process(input) != nil)
#endif
        }

        // Then
        #expect(messages.isEmpty, "\(messages)")
    }

    /// The kind of PNG that pngquant, TinyPNG, and most of the web optimizers
    /// produce.
    @Test(.enabled(if: isOwnLogReadable))
    func decompressingAPalettePNGLogsNothing() throws {
        // Given
        let palette = try #require(GraphicsSourceFormat.indexed.makeImage(width: 32, height: 32)?.cgImage)
        let png = try #require(Test.encode([palette], as: "public.png"))
        let input = try ImageDecoders.Default().decode(png).image
        #expect(input.cgImage?.colorSpace?.model == .indexed)

        // When
        let messages = try loggedMessages(containing: "CGBitmapContext") {
            #expect(ImageDecompression.decompress(image: input) !== input)
        }

        // Then
        #expect(messages.isEmpty, "\(messages)")
    }

    @Test(.enabled(if: isOwnLogReadable))
    func resizingACMYKJPEGLogsNothing() throws {
        // Given
        let cmyk = try #require(GraphicsSourceFormat.cmyk.makeImage(width: 64, height: 64)?.cgImage)
        let jpeg = try #require(Test.encode([cmyk], as: "public.jpeg"))
        let input = try ImageDecoders.Default().decode(jpeg).image
        #expect(input.cgImage?.colorSpace?.model == .cmyk)

        // When
        let messages = try loggedMessages(containing: "CGBitmapContext") {
            #expect(ImageProcessors.Resize(size: CGSize(width: 32, height: 32), unit: .pixels).process(input) != nil)
        }

        // Then
        #expect(messages.isEmpty, "\(messages)")
    }

    @Test(arguments: [
        (CGColorSpace.sRGB as String, true),
        (CGColorSpace.displayP3 as String, true),
        (CGColorSpace.itur_2100_PQ as String, true),
        (CGColorSpace.linearGray as String, true),
        (CGColorSpace.extendedSRGB as String, false),
        (CGColorSpace.extendedGray as String, false),
        (CGColorSpace.genericCMYK as String, false),
        (CGColorSpace.genericLab as String, false)
    ])
    func colorSpaceIsABitmapContextDestination(name: String, isDestination: Bool) throws {
        let colorSpace = try #require(CGColorSpace(name: name as CFString))
        #expect(colorSpace.isBitmapContextDestination == isDestination)
        if isDestination {
            // The other way round would log an error.
            #expect(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) != nil)
        }
    }

    @Test func indexedColorSpaceIsNotABitmapContextDestination() throws {
        let colorSpace = try #require(CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 0, colorTable: [0, 0, 0]))
        #expect(!colorSpace.isBitmapContextDestination)
    }
}

/// Source pixel formats other than 8-bit RGB and grayscale.
enum GraphicsSourceFormat: CaseIterable, Sendable {
    case cmyk
    case indexed
    case grayscale16
    case extendedRange

    /// The color space model of the canvas the image ends up drawn in.
    var expectedModel: CGColorSpaceModel {
        switch self {
        case .cmyk, .indexed, .extendedRange: .rgb
        case .grayscale16: .monochrome
        }
    }

    func makeImage(width: Int, height: Int) -> PlatformImage? {
        let cgImage: CGImage?
        switch self {
        case .cmyk:
            cgImage = Test.makeImage(width: width, height: height, colorSpace: CGColorSpaceCreateDeviceCMYK(), alphaInfo: .none, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        case .grayscale16:
            cgImage = Test.makeImage(width: width, height: height, bitsPerComponent: 16, colorSpace: CGColorSpaceCreateDeviceGray(), alphaInfo: .none, color: CGColor(gray: 0.5, alpha: 1))
        case .extendedRange:
            // The floating-point pixels an HDR image is decoded to.
            guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue) else {
                return nil
            }
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            cgImage = context.makeImage()
        case .indexed:
            // A two-color palette, the kind a palette PNG decodes to.
            let palette: [UInt8] = [255, 0, 0, 0, 0, 255]
            guard let space = CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 1, colorTable: palette) else {
                return nil
            }
            let pixels = Data((0..<(width * height)).map { UInt8($0 % 2) })
            guard let provider = CGDataProvider(data: pixels as CFData) else {
                return nil
            }
            cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: width,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
        return cgImage.map { PlatformImage(cgImage: $0) }
    }
}
