// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Nuke
import Foundation
import CoreGraphics
import OSLog
import Testing

#if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import UIKit
#endif

#if os(macOS)
import AppKit
#endif

private final class BundleToken {}

// Test data.
enum Test {
    static func url(forResource name: String, extension ext: String) -> URL {
        let bundle = Bundle(for: BundleToken.self)
        return bundle.url(forResource: name, withExtension: ext)!
    }

    static func data(name: String, extension ext: String) -> Data {
        let url = self.url(forResource: name, extension: ext)
        return try! Data(contentsOf: url)
    }

    static func image(named name: String) -> PlatformImage {
        let components = name.split(separator: ".")
        return self.image(named: String(components[0]), extension: String(components[1]))
    }

    static func image(named name: String, extension ext: String) -> PlatformImage {
        Test.container(named: name, extension: ext).image
    }

    static func container(named name: String, extension ext: String) -> ImageContainer {
        let data = Test.data(name: name, extension: ext)
        return try! ImageDecoders.Default().decode(data)
    }

    static let url = URL(string: "http://test.com/example.jpeg")!

    static let data: Data = Test.data(name: "fixture", extension: "jpeg")

    // Test.image size is 640 x 480 pixels
    static var image: PlatformImage {
        Test.image(named: "fixture", extension: "jpeg")
    }

    // Device RGB image of the given size filled with a solid color, opaque
    // unless the alpha info says otherwise.
    static func rgbImage(
        width: Int,
        height: Int,
        color: CGColor = CGColor(red: 0, green: 0, blue: 1, alpha: 1),
        alphaInfo: CGImageAlphaInfo = .noneSkipLast
    ) -> PlatformImage {
        platformImage(makeImage(width: width, height: height, alphaInfo: alphaInfo, color: color)!)
    }

    // Grayscale (monochrome color space) image for color-space-sensitive paths.
    static func grayscaleImage(width: Int, height: Int) -> PlatformImage {
        let gray = CGColorSpaceCreateDeviceGray()
        return platformImage(makeImage(width: width, height: height, colorSpace: gray, alphaInfo: .none, color: CGColor(gray: 0.5, alpha: 1))!)
    }

    // Test.image size is 640 x 480 pixels
    static var container: ImageContainer {
        ImageContainer(image: image)
    }

    static var request: ImageRequest {
        ImageRequest(url: Test.url)
    }

    static let urlResponse = HTTPURLResponse(
        url: Test.url,
        mimeType: "jpeg",
        expectedContentLength: 22_789,
        textEncodingName: nil
    )

    static let response = ImageResponse(
        container: .init(image: Test.image),
        request: Test.request,
        urlResponse: urlResponse,
        cacheType: nil
    )
}

extension ImageDecodingContext {
    static var mock: ImageDecodingContext {
        mock(data: Test.data)
    }

    static func mock(data: Data, isCompleted: Bool = true, previewPolicy: ImagePipeline.PreviewPolicy = .incremental) -> ImageDecodingContext {
        ImageDecodingContext(request: Test.request, data: data, isCompleted: isCompleted, previewPolicy: previewPolicy)
    }
}

extension ImageProcessingContext {
    static var mock: ImageProcessingContext {
        ImageProcessingContext(request: Test.request, response: Test.response, isCompleted: true)
    }
}

#if os(macOS)
extension NSImage {
    var cgImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
#endif

extension CGImage {
    var size: CGSize {
        CGSize(width: width, height: height)
    }
}

extension PlatformImage {
    var sizeInPixels: CGSize {
        cgImage!.size
    }
}

func _groups(regex: String, in text: String) -> [String] {
    do {
        let regex = try NSRegularExpression(pattern: regex)
        let results = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return results.map {
            String(text[Range($0.range(at: 1), in: text)!])
        }
    } catch let error {
        print("invalid regex: \(error.localizedDescription)")
        return []
    }
}

// Supports subranges as well.
func _createChunks(for data: Data, size: Int) -> [Data] {
    var chunks = [Data]()
    let endIndex = data.endIndex
    var offset = data.startIndex
    while offset < endIndex {
        let chunkSize = offset + size > endIndex ? endIndex - offset : size
        let chunk = data[(offset)..<(offset + chunkSize)]
        offset += chunkSize
        chunks.append(chunk)
    }
    return chunks
}

/// A directory in the temporary folder that no other test uses.
func makeUniqueDirectoryURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("NukeTests-\(UUID().uuidString)", isDirectory: true)
}

/// Runs the work and returns the messages it logged that contain the text:
/// what Core Graphics and Image I/O print to the console when they refuse
/// something and carry on.
///
/// Only the messages of the calling thread count, so the tests running
/// alongside can't add theirs: the frameworks log on the thread that made
/// the call. A test that calls it is enabled only if ``isOwnLogReadable``.
func loggedMessages(containing text: String, during work: () throws -> Void) throws -> [String] {
    guard let messages = try readLoggedMessages(containing: text, timeout: 5, during: work) else {
        Issue.record("The marker never reached the log store")
        return []
    }
    return messages
}

/// `true` if the log store returns the entries of this process. On GitHub's
/// macOS runners it returns none, so a test that reads the console is skipped
/// there rather than failed: iOS and tvOS run it.
let isOwnLogReadable: Bool = (try? readLoggedMessages(containing: "", timeout: 3, during: {})) != nil

/// Returns `nil` if a marker logged after the work doesn't reach the store in
/// time.
private func readLoggedMessages(containing text: String, timeout: TimeInterval, during work: () throws -> Void) throws -> [String]? {
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    var thread: UInt64 = 0
    pthread_threadid_np(nil, &thread)
    // The timestamps of the entries can be a little behind `Date()`.
    let start = Date().addingTimeInterval(-0.05)
    try work()
    // A message reaches the store a moment after it's logged, so it's read
    // once a marker logged after the work is there.
    let marker = UUID().uuidString
    Logger(subsystem: "com.github.kean.Nuke.Tests", category: "LoggedMessages").log("\(marker, privacy: .public)")
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        let entries = try store.getEntries(at: store.position(date: start))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.threadIdentifier == thread && $0.date >= start }
        if let end = entries.first(where: { $0.composedMessage == marker })?.date {
            return entries
                .filter { $0.date <= end && $0.composedMessage != marker && $0.composedMessage.contains(text) }
                .map(\.composedMessage)
        }
        guard Date() < deadline else {
            return nil
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
}

/// A seeded generator, so a randomized sequence of operations is the same on
/// every run and a failure reproduces.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Result extension

extension Result {
    var isSuccess: Bool {
        return value != nil
    }

    var isFailure: Bool {
        return error != nil
    }

    var value: Success? {
        switch self {
        case let .success(value):
            return value
        case .failure:
            return nil
        }
    }

    var error: Failure? {
        switch self {
        case .success:
            return nil
        case let .failure(error):
            return error
        }
    }
}
