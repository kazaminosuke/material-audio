// SPDX-License-Identifier: GPL-3.0-or-later
// Local playlist cover storage and cleanup (src/library/LocalLibrary.cpp).
import Foundation

public struct PlaylistCovers: Sendable {
    public static let maxCoverBytes = 32 * 1024 * 1024
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Validates a stored cover filename: alphanumeric/dash/underscore stem + `.jpg`, no path traversal.
    public static func isValidFilename(_ name: String) -> Bool {
        guard name.hasSuffix(".jpg") else { return false }
        let stem = name.dropLast(4)
        guard (1...96).contains(stem.utf8.count) else { return false }
        return stem.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
    }

    /// Safe file URL inside `directory` if the cover file exists and is not a symlink.
    public func url(for filename: String) -> URL? {
        guard !filename.isEmpty, Self.isValidFilename(filename) else { return nil }
        let manager = FileManager.default
        let candidate = directory.appendingPathComponent(filename)
        guard !isSymlink(directory), !isSymlink(candidate) else { return nil }
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        let baseResolved = directory.resolvingSymlinksInPath().path
        let fileResolved = candidate.resolvingSymlinksInPath().path
        let expected = URL(fileURLWithPath: baseResolved).appendingPathComponent(filename).path
        return fileResolved == expected ? candidate : nil
    }

    /// Writes `jpeg` under a unique filename so image caches immediately pick up the change,
    /// and removes the previous cover file if one existed.
    public func save(jpeg: Data, for playlistID: String, replacing previous: String? = nil) -> String? {
        guard !jpeg.isEmpty, jpeg.count <= Self.maxCoverBytes, !isSymlink(directory) else { return nil }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let stem = sanitizeStem(playlistID.hasPrefix("local:") ? String(playlistID.dropFirst(6)) : playlistID)
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        let name = "\(stem)-\(suffix).jpg"
        guard Self.isValidFilename(name) else { return nil }
        let target = directory.appendingPathComponent(name)
        do {
            try jpeg.write(to: target, options: .atomic)
        } catch {
            return nil
        }
        if let previous, previous != name { remove(filename: previous) }
        return name
    }

    public func remove(filename: String) {
        guard let existing = url(for: filename) else { return }
        try? FileManager.default.removeItem(at: existing)
    }

    /// Deletes any cover files in `directory` that are no longer referenced by any playlist.
    public func sweep(keeping active: Set<String>) {
        guard !isSymlink(directory),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for entry in entries where !active.contains(entry) {
            let candidate = directory.appendingPathComponent(entry)
            if !isSymlink(candidate) { try? FileManager.default.removeItem(at: candidate) }
        }
    }

    private func sanitizeStem(_ raw: String) -> String {
        let filtered = String(raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A) || v == 0x2D || v == 0x5F
        }.prefix(80))
        return filtered.isEmpty ? "cover" : filtered
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
