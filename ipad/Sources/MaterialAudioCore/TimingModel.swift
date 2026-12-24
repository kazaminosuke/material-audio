// SPDX-License-Identifier: GPL-3.0-or-later
// On-device lyric timing model manager: downloads a model (Japanese HuBERT v4
// or MMS 300M) from Hugging Face with resume support, cancellation, deletion, and SHA-256 verification.
import Foundation
import Observation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#endif

public enum ModelDownloadError: Error, Equatable, Sendable {
    case network
    case space
    case oversized
}

/// Streams a model download into a `.part` file on disk with optional Range resume.
public protocol TimingModelDownloader: Sendable {
    func download(from url: URL, to partURL: URL, resumeOffset: Int64, expectedSize: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let partURL: URL
    private let expectedSize: Int64
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var written: Int64
    private var lastReported: Double = -1
    private var continuation: CheckedContinuation<Void, Error>?
    private var completedResult: Result<Void, Error>?
    private var failure: Error?
    private var begun = false
    private let resumeOffset: Int64

    init(partURL: URL, resumeOffset: Int64, expectedSize: Int64,
         progress: @escaping @Sendable (Int64) -> Void) {
        self.partURL = partURL
        self.resumeOffset = resumeOffset
        self.written = resumeOffset
        self.expectedSize = expectedSize
        self.progress = progress
    }

    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        let alreadyFinished: Result<Void, Error>? = lock.withLock {
            if let result = completedResult {
                return result
            }
            self.continuation = continuation
            return nil
        }
        if let alreadyFinished {
            switch alreadyFinished {
            case .success: continuation.resume()
            case let .failure(error): continuation.resume(throwing: error)
            }
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard completedResult == nil else { return nil }
            completedResult = result
            try? fileHandle?.synchronize()
            try? fileHandle?.close()
            fileHandle = nil
            let c = continuation
            continuation = nil
            return c
        }
        guard let cont else { return }
        switch result {
        case .success: cont.resume()
        case let .failure(error): cont.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // NoLessSafeRedirectPolicy: refuse downgrade from HTTPS to HTTP.
        if task.originalRequest?.url?.scheme?.lowercased() == "https",
           request.url?.scheme?.lowercased() != "https" {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Stopped while the answer was on its way: the file may belong to the
        // next download already.
        guard lock.withLock({ completedResult == nil }) else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            lock.withLock { failure = ModelDownloadError.network }
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 416 {
            // Partial file offset is invalid on the server: drop it so retry starts cleanly.
            try? FileManager.default.removeItem(at: partURL)
            lock.withLock { failure = ModelDownloadError.network }
            completionHandler(.cancel)
            return
        }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            lock.withLock { failure = ModelDownloadError.network }
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 206, let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
            guard Self.matchesContentRange(contentRange, expectedOffset: resumeOffset, expectedTotal: expectedSize) else {
                try? FileManager.default.removeItem(at: partURL)
                lock.withLock { failure = ModelDownloadError.oversized }
                completionHandler(.cancel)
                return
            }
        }
        do {
            if !FileManager.default.fileExists(atPath: partURL.path) {
                _ = FileManager.default.createFile(atPath: partURL.path, contents: nil)
            }
            TimingModel.excludeFromBackup(partURL)
            let handle = try FileHandle(forWritingTo: partURL)
            var resetProgress = false
            if http.statusCode == 200 {
                try handle.truncate(atOffset: 0)
                lock.withLock {
                    written = 0
                    lastReported = -1
                    fileHandle = handle
                    begun = true
                }
                resetProgress = resumeOffset > 0
            } else {
                let offset = try handle.seekToEnd()
                lock.withLock {
                    written = Int64(offset)
                    fileHandle = handle
                    begun = true
                }
            }
            if resetProgress { progress(0) }
            completionHandler(.allow)
        } catch {
            lock.withLock { failure = ModelDownloadError.space }
            completionHandler(.cancel)
        }
    }

    private static func matchesContentRange(_ header: String, expectedOffset: Int64, expectedTotal: Int64) -> Bool {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return false }
        let body = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let slashParts = body.split(separator: "/", maxSplits: 1)
        guard slashParts.count == 2 else { return false }
        let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1)
        guard rangeParts.count == 2, let start = Int64(rangeParts[0]) else { return false }
        if start != expectedOffset { return false }
        if slashParts[1] != "*" {
            guard let total = Int64(slashParts[1]), total == expectedTotal else { return false }
        }
        return true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let action: Result<Int64?, Error> = lock.withLock {
            guard begun, let handle = fileHandle else { return .failure(ModelDownloadError.network) }
            if written + Int64(data.count) > expectedSize {
                try? handle.truncate(atOffset: 0)
                failure = ModelDownloadError.oversized
                return .failure(ModelDownloadError.oversized)
            }
            do {
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                let ratio = expectedSize > 0 ? Double(written) / Double(expectedSize) : 1
                if ratio - lastReported >= 0.002 || ratio >= 1 {
                    lastReported = ratio
                    return .success(written)
                }
                return .success(nil)
            } catch {
                failure = ModelDownloadError.space
                return .failure(ModelDownloadError.space)
            }
        }
        switch action {
        case let .success(reported?): progress(reported)
        case .success(nil): break
        case .failure: dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (storedFailure, total) = lock.withLock { (failure, written) }
        if let storedFailure {
            finish(.failure(storedFailure))
        } else if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(ModelDownloadError.network))
            }
        } else if total == expectedSize {
            finish(.success(()))
        } else {
            finish(.failure(ModelDownloadError.network))
        }
    }
}

public struct URLSessionTimingModelDownloader: TimingModelDownloader {
    public init() {}

    public func download(from url: URL, to partURL: URL, resumeOffset: Int64, expectedSize: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        request.setValue("Swiftify", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if resumeOffset > 0 {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60

        let delegate = StreamingDownloadDelegate(partURL: partURL, resumeOffset: resumeOffset,
                                                 expectedSize: expectedSize, progress: progress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        try await withTaskCancellationHandler {
            defer { session.finishTasksAndInvalidate() }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(continuation)
                if Task.isCancelled {
                    task.cancel()
                    session.invalidateAndCancel()
                    delegate.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
            delegate.cancel()
        }
    }
}

/// A downloadable on-device lyric timing model.
/// Matches PC `AiModel` (src/ai/AiModels.h/.cpp) and `contract.md` §4.
@MainActor
@Observable
public final class TimingModel {
    public enum State: String, Equatable, Sendable {
        case absent
        case downloading
        case checking
        case ready
    }

    public struct Spec: Equatable, Sendable {
        public var id: String
        public var name: String
        public var license: String
        public var repository: String
        public var revision: String
        public var file: String
        public var size: Int64
        public var sha256: String
        /// Bytes the app must still be allowed to take for a run; 0 asks nothing.
        public var freeMemory: Int64

        public var page: URL {
            URL(string: "https://huggingface.co/\(repository)")!
        }

        public var downloadURL: URL {
            URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")!
        }

        public init(id: String, name: String, license: String, repository: String,
                    revision: String, file: String, size: Int64, sha256: String,
                    freeMemory: Int64 = 0) {
            self.id = id
            self.name = name
            self.license = license
            self.repository = repository
            self.revision = revision
            self.file = file
            self.size = size
            self.sha256 = sha256.lowercased()
            self.freeMemory = freeMemory
        }

        /// Exact verified spec from PC `src/ai/AiModels.cpp` (lines 258-261):
        /// mikasa0231 Japanese HuBERT v4 (MatMul-INT8 ONNX, ~122 MB, Apache-2.0).
        public static let hubertJapanese = Spec(
            id: "hubert-ja",
            name: "Japanese HuBERT v4",
            license: "Apache-2.0",
            repository: "mikasa0231/japanese-hubert-base-phoneme-ctc-v4-onnx",
            revision: "1d6391f253afc3cb43c1acf527f3018bd8d01419",
            file: "phoneme_ctc.onnx",
            size: 121_989_701,
            sha256: "bd1e2e2459528f1c33be0e8fef98754334dbbad9c4403322667e2feca3b8c177"
        )

        /// As in PC `src/ai/AiModels.cpp`: MMS 300M (Q8 ONNX, ~356 MB), for
        /// non-commercial use only. Its run took up to 704 MiB on a PC.
        public static let mms300m = Spec(
            id: "mms-300m",
            name: "MMS 300M",
            license: "CC BY-NC 4.0",
            repository: "romara-labs/mms-300m-1130-forced-aligner-ONNX",
            revision: "f515b917cf1f4f14d12a4768940cd8b4eb3e2119",
            file: "model.q8.onnx",
            size: 356_289_622,
            sha256: "bef3271b8f4496fd173da1d2392c4bc7d496e0245cf1e8700481f812795b4abe",
            freeMemory: 900 * 1024 * 1024
        )
    }

    /// Room left on disk after downloading (matches PC `kSpare = 256 MiB`).
    public nonisolated static let defaultSpareBytes: Int64 = 256 * 1024 * 1024

    public let id: String
    public var modelId: String { id }
    public let name: String
    public var about: String {
        id == Spec.mms300m.id
            ? tr("Corrects lyrics in Latin letters that already have line times. Runs on the CPU. For non-commercial use only.")
            : tr("Compact model for Japanese phonemes. Runs on the CPU.")
    }
    public let license: String
    public let page: URL
    public let downloadURL: URL
    public let size: Int64
    public let sha256: String
    public let freeMemory: Int64

    public private(set) var state: State = .absent
    public var isReady: Bool { state == .ready }
    public private(set) var progress: Double = 0
    /// "", "network", "space", or "damaged" (exact PC `ModelRow.qml` error codes).
    public private(set) var error: String = ""

    public let directory: URL
    public let path: URL
    public let partPath: URL

    @ObservationIgnored public var onStateChanged: (() -> Void)?
    @ObservationIgnored private let downloader: TimingModelDownloader
    @ObservationIgnored private let availableSpace: @Sendable (URL) -> Int64?
    @ObservationIgnored private let spareBytes: Int64
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    public init(directory: URL, spec: Spec = .hubertJapanese,
                downloader: TimingModelDownloader = URLSessionTimingModelDownloader(),
                spareBytes: Int64 = TimingModel.defaultSpareBytes,
                availableSpace: @escaping @Sendable (URL) -> Int64? = { TimingModel.systemAvailableSpace(at: $0) }) {
        self.id = spec.id
        self.name = spec.name
        self.license = spec.license
        self.page = spec.page
        self.downloadURL = spec.downloadURL
        self.size = spec.size
        self.sha256 = spec.sha256
        self.freeMemory = spec.freeMemory
        self.directory = directory
        let ext = (spec.file as NSString).pathExtension
        let filename = ext.isEmpty ? spec.id : "\(spec.id).\(ext)"
        self.path = directory.appendingPathComponent(filename)
        self.partPath = directory.appendingPathComponent(filename + ".part")
        self.downloader = downloader
        self.spareBytes = spareBytes
        self.availableSpace = availableSpace

        // It was verified when it arrived (matching PC `AiModel` constructor).
        if Self.fileSize(at: path) == spec.size {
            Self.excludeFromBackup(directory)
            Self.excludeFromBackup(path)
            self.state = .ready
            self.progress = 1
        }
    }

    public func download() {
        guard state == .absent else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.excludeFromBackup(directory)
        } catch {
            return fail("space")
        }
        var existingPart = Self.fileSize(at: partPath) ?? 0
        if existingPart > size {
            try? FileManager.default.removeItem(at: partPath)
            existingPart = 0
        }
        let remaining = max(0, size - existingPart)
        if let available = availableSpace(directory), available < remaining + spareBytes {
            return fail("space")
        }

        generation &+= 1
        let ticket = generation
        let initialProgress = size > 0 ? Double(existingPart) / Double(size) : 0
        set(state: .downloading, progress: initialProgress, error: "")

        let url = downloadURL
        let part = partPath
        let finalPath = path
        let expectedSize = size
        let expectedHash = sha256
        let dl = downloader

        task = Task { [weak self] in
            do {
                if existingPart < expectedSize {
                    try await dl.download(from: url, to: part, resumeOffset: existingPart,
                                          expectedSize: expectedSize) { [weak self] bytes in
                        let ratio = expectedSize > 0 ? min(1, max(0, Double(bytes) / Double(expectedSize))) : 1
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == ticket, self.state == .downloading else { return }
                            self.progress = ratio
                        }
                    }
                }
                guard let self, self.generation == ticket, self.state == .downloading else { return }
                guard Self.fileSize(at: part) == expectedSize else {
                    self.fail("network")
                    return
                }
                self.set(state: .checking, progress: 1, error: "")
                let digest = await Task.detached(priority: .utility) {
                    Self.sha256Hex(of: part)
                }.value
                guard self.generation == ticket, self.state == .checking else { return }
                guard digest == expectedHash else {
                    try? FileManager.default.removeItem(at: part)
                    self.fail("damaged")
                    return
                }
                try? FileManager.default.removeItem(at: finalPath)
                do {
                    try FileManager.default.moveItem(at: part, to: finalPath)
                } catch {
                    self.fail("space")
                    return
                }
                Self.excludeFromBackup(finalPath)
                self.set(state: .ready, progress: 1, error: "")
            } catch is CancellationError {
                // Cancelled: `.part` is kept so retrying resumes where it stopped.
            } catch let dlError as ModelDownloadError {
                guard let self, self.generation == ticket else { return }
                switch dlError {
                case .space: self.fail("space")
                case .oversized:
                    try? FileManager.default.removeItem(at: part)
                    self.fail("damaged")
                case .network: self.fail("network")
                }
            } catch {
                guard let self, self.generation == ticket else { return }
                self.fail("network")
            }
        }
    }

    /// Cancels an active download or check, keeping `.part` so the next download resumes.
    public func cancel() {
        guard state == .downloading || state == .checking else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        set(state: .absent, progress: 0, error: "")
    }

    /// Removes both the installed model and any partial download.
    public func remove() {
        if state == .downloading || state == .checking {
            generation &+= 1
            task?.cancel()
            task = nil
        }
        try? FileManager.default.removeItem(at: path)
        try? FileManager.default.removeItem(at: partPath)
        set(state: .absent, progress: 0, error: "")
    }

    public func waitForWork() async {
        await task?.value
    }

    private func fail(_ reason: String) {
        task = nil
        set(state: .absent, progress: 0, error: reason)
    }

    private func set(state: State, progress: Double, error: String) {
        let stateChanged = self.state != state
        self.state = state
        self.progress = progress
        self.error = error
        if stateChanged { onStateChanged?() }
    }

    static func fileSize(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        return Int64(size)
    }

    public nonisolated static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data
            do {
                guard let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty else { break }
                chunk = data
            } catch {
                return nil
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    public nonisolated static func excludeFromBackup(_ url: URL) {
        #if os(iOS) || os(macOS)
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
        #endif
    }

    public nonisolated static func systemAvailableSpace(at directory: URL) -> Int64? {
        #if os(iOS) || os(macOS)
        if let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        if let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let capacity = values.volumeAvailableCapacity {
            return Int64(capacity)
        }
        #elseif canImport(Glibc)
        var stat = statvfs()
        if statvfs(directory.path, &stat) == 0 {
            return Int64(stat.f_bavail) * Int64(stat.f_frsize)
        }
        #endif
        return nil
    }
}
