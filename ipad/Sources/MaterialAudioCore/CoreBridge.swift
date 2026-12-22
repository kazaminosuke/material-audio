// SPDX-License-Identifier: GPL-3.0-or-later
import CSwiftifyCore
import Foundation

public struct CoreError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }

    public var isSuperseded: Bool { message == "the request was replaced by a newer one" }

    /// The core answers in fixed sentences; this is what each means here.
    public var catalogError: CatalogError {
        switch message {
        case "Could not communicate with YouTube Music.",
             "Could not seek within the YouTube Music stream.": return .unreachable
        case "This song cannot be played.", "This item is unavailable on YouTube Music.": return .unavailable
        case "YouTube Music refused this request.", "YouTube Music stopped sending this song.": return .refused
        case "YouTube Music did not confirm the supplied signed-in session.": return .sessionExpired
        default: return .failed
        }
    }
}

/// The Rust core. Its calls return at once; each result arrives as a numbered
/// completion, which is matched here to whoever is waiting for it.
public final class CoreBridge: @unchecked Sendable {
    let handle: OpaquePointer
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.swiftify.materialaudio.core")
    private var nextID: UInt64 = 0
    private var waiting: [UInt64: CheckedContinuation<String, Error>] = [:]

    public init?() {
        guard let handle = swiftify_core_new() else { return nil }
        self.handle = handle
        swiftify_core_set_completion_callback(handle, { context in
            guard let context else { return }
            let bridge = Unmanaged<CoreBridge>.fromOpaque(context).takeUnretainedValue()
            bridge.queue.async { [weak bridge] in bridge?.drain() }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        // Waits for a callback under way, so none sees a freed object.
        swiftify_core_set_completion_callback(handle, nil, nil)
        swiftify_core_free(handle)
    }

    private func drain() {
        var id: UInt64 = 0
        var ok = false
        var payload: UnsafeMutablePointer<CChar>?
        while swiftify_core_take_completion(handle, &id, &ok, &payload) {
            let text = Self.take(payload) ?? ""
            payload = nil
            let continuation = lock.withLock { waiting.removeValue(forKey: id) }
            if ok { continuation?.resume(returning: text) } else { continuation?.resume(throwing: CoreError(text)) }
        }
    }

    /// Copy a string the core handed out and give it back.
    static func take(_ value: UnsafeMutablePointer<CChar>?) -> String? {
        guard let value else { return nil }
        defer { swiftify_string_free(value) }
        return String(cString: value)
    }

    /// Throw what a synchronous call said went wrong.
    static func check(_ value: UnsafeMutablePointer<CChar>?) throws {
        if let message = take(value) { throw CoreError(message) }
    }

    /// Run an asynchronous call. Cancelling withdraws reads the core can stop.
    func call(_ start: (OpaquePointer, UInt64) -> Void) async throws -> String {
        try Task.checkCancellation()
        let id = lock.withLock { () -> UInt64 in
            nextID += 1
            return nextID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting[id] = continuation }
                start(handle, id)
                // cancelled before the core knew the request: say it again
                if Task.isCancelled { swiftify_core_youtube_cancel_request(handle, id) }
            }
        } onCancel: {
            swiftify_core_youtube_cancel_request(handle, id)
        }
    }

    public func request(_ body: [String: Any]) async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = String(decoding: data, as: UTF8.self)
        return try await call { swiftify_core_youtube_request($0, $1, json) }
    }

    /// An empty session signs out. Never log what is passed here.
    public func setSession(_ json: String) async throws {
        _ = try await call { swiftify_core_youtube_set_session($0, $1, json) }
    }

    public func setLocale(_ language: String) { swiftify_core_youtube_set_locale(handle, language) }

    /// A song as the PC's models take it: 16 kHz mono 16-bit little-endian.
    public func hear(_ song: String) async throws -> Data {
        let base64 = try await call { swiftify_core_hear($0, $1, song) }
        guard let data = Data(base64Encoded: base64) else { throw CoreError("unreadable audio") }
        return data
    }
}
