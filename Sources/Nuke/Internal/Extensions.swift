// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation
import CryptoKit
import os

extension String {
    /// Calculates SHA1 from the given string and returns its hex representation.
    ///
    /// ```swift
    /// print("http://test.com".sha1)
    /// // prints "50334ee0b51600df6397ce93ceed4728c37fee4e"
    /// ```
    var sha1: String {
        // Hashes the UTF-8 in place and writes the hex straight into the new
        // string: no `Data` copy of the key, no array behind the digest's
        // iterator, and no buffer to copy the hex out of. `withUTF8` only
        // copies a string that isn't contiguous UTF-8, e.g. a bridged one.
        var string = self
        var hasher = Insecure.SHA1()
        string.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        return hasher.finalize().withUnsafeBytes { digest in
            String(unsafeUninitializedCapacity: digest.count * 2) { buffer in
                var i = 0
                for byte in digest {
                    buffer[i] = sha1HexChars[Int(byte >> 4)]
                    buffer[i &+ 1] = sha1HexChars[Int(byte & 0x0F)]
                    i &+= 2
                }
                return i
            }
        }
    }
}

private let sha1HexChars: [UInt8] = Array("0123456789abcdef".utf8)

extension URL {
    /// The URL with nothing that could carry a secret, for an error message or
    /// a log: no credentials, and the query and the fragment are replaced with
    /// a mark, so the reader knows they were there. A `data` URL is the image
    /// itself, so it's only the scheme.
    var redactedDescription: String {
        guard scheme != "data" else { return "data:…" }
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return "<url>"
        }
        let isTruncated = components.query != nil || components.fragment != nil
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return (components.string ?? "<url>") + (isTruncated ? "?…" : "")
    }

    var isLocalResource: Bool {
        // URI schemes are case-insensitive (RFC 3986).
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "file" || scheme == "data"
    }
}

extension ImageRequest.Priority {
    var taskPriority: TaskPriority {
        switch self {
        case .veryLow: return .veryLow
        case .low: return .low
        case .normal: return .normal
        case .high: return .high
        case .veryHigh: return .veryHigh
        }
    }
}

struct AnonymousCancellable: Cancellable {
    let onCancel: @Sendable () -> Void

    func cancel() {
        onCancel()
    }
}

@concurrent func performInBackground<T>(_ closure: @Sendable () -> T) async -> T {
    closure()
}

/// Holds one task until the gate is opened, from any thread. Waiting on an
/// open gate returns immediately.
final class OneShotGate: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var isOpen = false
        var waiter: UnsafeContinuation<Void, Never>?
    }

    /// Runs on the caller's executor: a plain `async` method would hop to the
    /// global one and back.
    nonisolated(nonsending) func wait() async {
        // The gate is usually open by the time the task runs, and suspending
        // would cost it a trip through the executor.
        guard !state.withLock({ $0.isOpen }) else {
            return
        }
        await withUnsafeContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen {
                    state.waiter = continuation
                }
                return state.isOpen
            }
            if isOpen {
                continuation.resume()
            }
        }
    }

    func open() {
        let waiter = state.withLock { state in
            state.isOpen = true
            return state.waiter.take()
        }
        waiter?.resume()
    }
}
