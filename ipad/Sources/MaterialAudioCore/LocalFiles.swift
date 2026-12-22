// SPDX-License-Identifier: GPL-3.0-or-later
// The person's own files, read by the core as the PC app reads its library.
import CSwiftifyCore
import Foundation

struct LocalTags: Decodable {
    var title: String?
    var artist: String?
    var album: String?
    var durationMs: Int
    var artworkPath: String?
}

public enum LocalFiles {
    /// nil when the file is not audio the core can play.
    static func tags(of url: URL, artworkInto directory: URL?) -> LocalTags? {
        var error: UnsafeMutablePointer<CChar>?
        let found: UnsafeMutablePointer<CChar>?
        if let directory {
            found = swiftify_read_local_tags(url.path, directory.path, &error)
        } else {
            found = swiftify_read_local_tags(url.path, nil, &error)
        }
        _ = CoreBridge.take(error)
        guard let json = CoreBridge.take(found) else { return nil }
        return try? JSONDecoder().decode(LocalTags.self, from: Data(json.utf8))
    }

    /// The words kept inside a file, as LRC, TTML or plain text.
    public static func lyrics(of url: URL) -> String? {
        CoreBridge.take(swiftify_read_local_lyrics(url.path))
    }
}

extension LibraryStore {
    /// The picture that came with an imported file, kept beside it.
    public func pictureURL(of track: Track) -> URL? { url(of: track)?.appendingPathExtension("picture") }

    /// Copy one chosen file in. Throws for what cannot be played.
    @discardableResult
    public func bringIn(_ source: URL) async throws -> Track {
        let track = try await Task.detached { [musicDirectory] in
            try Self.copyIn(source, to: musicDirectory)
        }.value
        add(track)
        return track
    }

    /// With what its tags say, and its picture.
    private nonisolated static func copyIn(_ source: URL, to musicDirectory: URL) throws -> Track {
        let pictures = FileManager.default.temporaryDirectory
            .appendingPathComponent("covers-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pictures) }
        guard let found = LocalFiles.tags(of: source, artworkInto: pictures), found.durationMs > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let track = try copyIn(source, to: musicDirectory, title: found.title, artist: found.artist,
                               album: found.album, durationMs: found.durationMs)
        if let cover = found.artworkPath,
           let target = url(of: track, in: musicDirectory)?.appendingPathExtension("picture"),
           let size = try? URL(fileURLWithPath: cover).resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 8 * 1024 * 1024 {
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: cover), to: target)
        }
        return track
    }
}
