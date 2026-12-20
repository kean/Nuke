// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import os

// The records send an `os_signpost` interval for every task, job, and stage
// they record, so Instruments shows the same timeline as ``ImageTask/Metrics``.
//
// The signposts are sent, and their messages built, whether a tool records
// them or not. A message with one argument allocates a third of what one with
// two does, so the messages put their text in a single string.

extension ImagePipeline.Diagnostics {
    /// The default ``ImagePipeline/Configuration-swift.struct/signpostLog``.
    static let defaultSignpostLog = OSLog(subsystem: "com.github.kean.Nuke.ImagePipeline", category: "Image Loading")
}

extension ImagePipeline.Diagnostics.Job.Kind {
    var signpostName: StaticString {
        switch self {
        case .loadImage: "LoadImage"
        case .fetchOriginalImage: "FetchOriginalImage"
        case .fetchOriginalData: "FetchOriginalData"
        case .loadData: "LoadData"
        case .unknown: "Job"
        }
    }
}

extension ImagePipeline.Diagnostics.Stage.Kind {
    var signpostName: StaticString {
        switch self {
        case .memoryLookup: "MemoryLookup"
        case .diskLookup: "DiskLookup"
        case .willLoadData: "WillLoadData"
        case .download: "Download"
        case .diskStore: "DiskStore"
        case .decode: "Decode"
        case .process: "Process"
        case .decompress: "Decompress"
        case .memoryStore: "MemoryStore"
        case .unknown: "Stage"
        }
    }
}

extension ImagePipeline.Diagnostics.Stage {
    /// What the stage did, such as `"network · 12345 bytes · HTTP 200"`, for
    /// the end of its interval.
    ///
    /// The signposts are sent whether a tool records them or not, so this is
    /// built for every stage: in one string, and with the byte counts as
    /// numbers, which a `ByteCountFormatter` would take several microseconds
    /// to spell.
    var signpostMessage: String {
        var text = ""
        func append(_ part: String) {
            if !text.isEmpty {
                text += " · "
            }
            text += part
        }
        if isProgressive == true {
            append("preview")
        }
        if let result {
            append(result.rawValue)
        }
        if let source {
            append(source.rawValue)
        }
        if let bytes {
            append("\(bytes) bytes")
        }
        if let resumedBytes, resumedBytes > 0 {
            append("\(resumedBytes) bytes resumed")
        }
        if let statusCode {
            append("HTTP \(statusCode)")
        }
        if let decoder {
            append(decoder)
        }
        if let processor {
            append(processor)
        }
        if let format {
            append(format)
        }
        if let pixels {
            append("\(pixels.width)×\(pixels.height)")
        }
        return text
    }
}

extension ImageRequest {
    /// The request as the signposts describe it: the URL, or the image ID of
    /// a closure, and the processors.
    var signpostMessage: String {
        var text = url?.absoluteString ?? imageID ?? ""
        if !processors.isEmpty {
            text += " · " + processors.map(\.identifier).joined(separator: ", ")
        }
        return text
    }
}
