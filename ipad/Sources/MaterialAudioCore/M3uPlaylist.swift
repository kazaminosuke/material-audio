// SPDX-License-Identifier: GPL-3.0-or-later
// Bounded UTF-8 M3U / M3U8 playlist parser, local-library matcher, and exporter
// (src/library/M3uPlaylist.cpp).
import Foundation

/// One parsed location line from an M3U / M3U8 playlist, paired with any
/// preceding `#EXTINF` metadata.
public struct M3uEntry: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case localPath
        case youtubeTrack
        case spotifyTrack
        case unsupportedURL
    }

    public var kind: Kind
    /// Trimmed location line as written in the playlist.
    public var rawLocation: String
    /// Decoded path for `.localPath`, or validated track ID for `.youtubeTrack` / `.spotifyTrack`.
    public var target: String
    /// Optional title parsed from `#EXTINF`.
    public var title: String
    /// Optional artist parsed from `#EXTINF` (`Artist - Title`) or `#EXTART`.
    public var artist: String
    /// Duration in milliseconds from `#EXTINF` (0 when unknown or negative).
    public var durationMs: Int

    public init(kind: Kind, rawLocation: String, target: String,
                title: String = "", artist: String = "", durationMs: Int = 0) {
        self.kind = kind
        self.rawLocation = rawLocation
        self.target = target
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
    }
}

public struct M3uDocument: Hashable, Sendable {
    public var playlistName: String
    public var entries: [M3uEntry]
    public var extended: Bool
    public var truncated: Bool
    public var error: String?

    public var isValid: Bool { error == nil }

    public init(playlistName: String = "", entries: [M3uEntry] = [],
                extended: Bool = false, truncated: Bool = false, error: String? = nil) {
        self.playlistName = playlistName
        self.entries = entries
        self.extended = extended
        self.truncated = truncated
        self.error = error
    }
}

public enum M3uMatchedItem: Sendable {
    case local(Track)
    case youtube(M3uEntry)
    case spotify(M3uEntry)
}

public struct M3uMatchResult: Sendable {
    public var localTracks: [Track]
    public var youtubeEntries: [M3uEntry]
    public var spotifyEntries: [M3uEntry]
    public var orderedMatches: [M3uMatchedItem]
    public var unmatchedCount: Int

    public init(localTracks: [Track] = [], youtubeEntries: [M3uEntry] = [],
                spotifyEntries: [M3uEntry] = [], orderedMatches: [M3uMatchedItem] = [],
                unmatchedCount: Int = 0) {
        self.localTracks = localTracks
        self.youtubeEntries = youtubeEntries
        self.spotifyEntries = spotifyEntries
        self.orderedMatches = orderedMatches
        self.unmatchedCount = unmatchedCount
    }
}

public struct M3uImportOutcome: Hashable, Sendable {
    public var playlist: Card?
    public var importedCount: Int
    public var unmatchedCount: Int
    public var totalCount: Int
    public var playlistName: String
    public var error: String?

    public var ok: Bool { error == nil && playlist != nil }

    public init(playlist: Card? = nil, importedCount: Int = 0, unmatchedCount: Int = 0,
                totalCount: Int = 0, playlistName: String = "", error: String? = nil) {
        self.playlist = playlist
        self.importedCount = importedCount
        self.unmatchedCount = unmatchedCount
        self.totalCount = totalCount
        self.playlistName = playlistName
        self.error = error
    }
}

public enum M3uPlaylist {
    public static let maxFileBytes = 4 * 1024 * 1024 // 4 MiB
    public static let maxEntries = 5000
    public static let maxLineChars = 8192
    public static let maxPlaylistNameChars = 200
    private static let maxDurationSeconds = 7.0 * 24.0 * 3600.0

    // MARK: - Sanitization & Naming

    public static func sanitizeLine(_ text: String, maxChars: Int = 512) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(min(text.unicodeScalars.count, maxChars))
        var count = 0
        var lastSpace = true
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x0D || v == 0x0A || v == 0x09 || v == 0x2028 || v == 0x2029 {
                if !lastSpace && count < maxChars {
                    result.append(" ")
                    count += 1
                    lastSpace = true
                }
                continue
            }
            if v < 0x20 || v == 0x7F {
                continue
            }
            if scalar.properties.isWhitespace {
                if !lastSpace && count < maxChars {
                    result.append(" ")
                    count += 1
                    lastSpace = true
                }
                continue
            }
            if count >= maxChars { break }
            result.append(scalar)
            count += 1
            lastSpace = false
        }
        while let last = result.last, last.properties.isWhitespace {
            result.removeLast()
        }
        return String(result)
    }

    public static func suggestedFilename(for playlistName: String) -> String {
        var stem = sanitizeLine(playlistName, maxChars: 100)
        let lower = stem.lowercased()
        if lower.hasSuffix(".m3u8") {
            stem.removeLast(5)
        } else if lower.hasSuffix(".m3u") {
            stem.removeLast(4)
        }
        let unsafe: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        stem = String(stem.map { unsafe.contains($0) ? "-" : $0 })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.hasPrefix(".") || stem.hasPrefix("-") {
            stem.removeFirst()
            stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while stem.hasSuffix(".") {
            stem.removeLast()
            stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if stem.isEmpty { stem = "playlist" }
        return stem + ".m3u8"
    }

    // MARK: - Parsing

    public static func parse(data: Data, fallbackName: String = "") -> M3uDocument {
        if data.count > maxFileBytes {
            return M3uDocument(error: tr("Playlist file is too large."))
        }
        if data.contains(0) {
            return M3uDocument(error: tr("The playlist file is not valid UTF-8."))
        }
        guard var text = String(data: data, encoding: .utf8) else {
            return M3uDocument(error: tr("The playlist file is not valid UTF-8."))
        }
        if text.unicodeScalars.first == "\u{FEFF}" {
            text.unicodeScalars.removeFirst()
        }

        var doc = M3uDocument()
        var pendingDurationMs = 0
        var pendingArtist = ""
        var pendingTitle = ""

        func clearPending() {
            pendingDurationMs = 0
            pendingArtist = ""
            pendingTitle = ""
        }

        let scalars = text.unicodeScalars
        var pos = scalars.startIndex
        let end = scalars.endIndex

        while pos < end {
            var lineEnd = pos
            var lineCount = 0
            while lineEnd < end, scalars[lineEnd] != "\n", scalars[lineEnd] != "\r" {
                lineEnd = scalars.index(after: lineEnd)
                lineCount += 1
            }

            let nextPos: String.UnicodeScalarView.Index
            if lineEnd < end {
                let after = scalars.index(after: lineEnd)
                if scalars[lineEnd] == "\r", after < end, scalars[after] == "\n" {
                    nextPos = scalars.index(after: after)
                } else {
                    nextPos = after
                }
            } else {
                nextPos = end
            }

            defer { pos = nextPos }

            if lineCount > maxLineChars {
                clearPending()
                continue
            }

            let line = String(scalars[pos..<lineEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#") {
                let upper = line.uppercased()
                if upper == "#EXTM3U" || upper.hasPrefix("#EXTM3U ") || upper.hasPrefix("#EXTM3U\t") {
                    doc.extended = true
                } else if upper.hasPrefix("#PLAYLIST:") {
                    if doc.playlistName.isEmpty {
                        doc.playlistName = sanitizeLine(String(line.dropFirst(10)), maxChars: maxPlaylistNameChars)
                    }
                } else if upper.hasPrefix("#EXTINF:") {
                    let parsed = parseExtInf(String(line.dropFirst(8)))
                    pendingDurationMs = parsed.durationMs
                    pendingArtist = parsed.artist
                    pendingTitle = parsed.title
                } else if upper.hasPrefix("#EXTART:") {
                    if pendingArtist.isEmpty {
                        pendingArtist = sanitizeLine(String(line.dropFirst(8)), maxChars: 256)
                    }
                }
                continue
            }

            if doc.entries.count >= maxEntries {
                doc.truncated = true
                break
            }

            let entry: M3uEntry
            if let ytID = parseYouTubeTrackID(line) {
                entry = M3uEntry(kind: .youtubeTrack, rawLocation: line, target: ytID,
                                 title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
            } else if let spotifyResult = parseSpotifyLink(line) {
                if let trackID = spotifyResult {
                    entry = M3uEntry(kind: .spotifyTrack, rawLocation: line, target: trackID,
                                     title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
                } else {
                    entry = M3uEntry(kind: .unsupportedURL, rawLocation: line, target: "",
                                     title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
                }
            } else if line.lowercased().hasPrefix("file:") {
                if let localPath = decodeLocalFileURL(line) {
                    entry = M3uEntry(kind: .localPath, rawLocation: line, target: localPath,
                                     title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
                } else {
                    entry = M3uEntry(kind: .unsupportedURL, rawLocation: line, target: "",
                                     title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
                }
            } else if hasNonFileURLScheme(line) {
                entry = M3uEntry(kind: .unsupportedURL, rawLocation: line, target: "",
                                 title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
            } else {
                entry = M3uEntry(kind: .localPath, rawLocation: line, target: line,
                                 title: pendingTitle, artist: pendingArtist, durationMs: pendingDurationMs)
            }

            clearPending()
            doc.entries.append(entry)
        }

        if doc.playlistName.isEmpty {
            doc.playlistName = sanitizeLine(fallbackName, maxChars: maxPlaylistNameChars)
        }
        return doc
    }

    public static func parseFile(at url: URL) -> M3uDocument {
        guard url.isFileURL else {
            return M3uDocument(error: tr("Could not read the playlist file."))
        }
        #if !os(Linux)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return M3uDocument(error: tr("Could not read the playlist file."))
        }
        if let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = vals.fileSize, size > maxFileBytes {
            return M3uDocument(error: tr("Playlist file is too large."))
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return M3uDocument(error: tr("Could not read the playlist file."))
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
        } catch {
            return M3uDocument(error: tr("Could not read the playlist file."))
        }
        if data.count > maxFileBytes {
            return M3uDocument(error: tr("Playlist file is too large."))
        }

        let fallback = url.deletingPathExtension().lastPathComponent
        return parse(data: data, fallbackName: fallback)
    }

    // MARK: - Strict In-Memory Matching (No Filesystem Reads)

    public static func match(
        entries: [M3uEntry],
        indexedLocalTracks: [Track],
        localURL: (Track) -> URL?,
        baseDirectory: String? = nil
    ) -> M3uMatchResult {
        struct IndexedRecord {
            let trackIndex: Int
            let cleanPath: String
            let lowerPath: String
            let parentDirLower: String
            let foldedTitle: String
            let foldedArtist: String
        }

        var records: [IndexedRecord] = []
        records.reserveCapacity(indexedLocalTracks.count)

        var byExactPath: [String: Int] = [:]
        var byLowerPath: [String: Int] = [:]
        var byFileName: [String: [Int]] = [:]
        var byFileNameLower: [String: [Int]] = [:]
        var byFoldedArtistTitle: [String: [Int]] = [:]
        var byFoldedTitle: [String: [Int]] = [:]

        for (index, track) in indexedLocalTracks.enumerated() where track.isLocalFile {
            guard let rawPath = localURL(track)?.path, !rawPath.isEmpty else { continue }
            let clean = normalizeLexicalPath(rawPath)
            let lower = clean.lowercased()
            let fileName = extractFileName(clean)
            let parentLower = extractParentDir(clean).lowercased()
            let fTitle = TextMatch.folded(track.title)
            let fArtist = TextMatch.folded(track.artist)

            let recIdx = records.count
            records.append(IndexedRecord(
                trackIndex: index,
                cleanPath: clean,
                lowerPath: lower,
                parentDirLower: parentLower,
                foldedTitle: fTitle,
                foldedArtist: fArtist
            ))

            byExactPath[clean] = recIdx
            if byLowerPath[lower] == nil { byLowerPath[lower] = recIdx }
            if !fileName.isEmpty {
                byFileName[fileName, default: []].append(recIdx)
                byFileNameLower[fileName.lowercased(), default: []].append(recIdx)
            }
            if !fTitle.isEmpty {
                byFoldedTitle[fTitle, default: []].append(recIdx)
                if !fArtist.isEmpty {
                    byFoldedArtistTitle[fArtist + "\0" + fTitle, default: []].append(recIdx)
                }
            }
        }

        let cleanBase = baseDirectory.flatMap { $0.isEmpty ? nil : normalizeLexicalPath($0) }

        func disambiguate(_ candidates: [Int], parentLower: String, entry: M3uEntry) -> Int? {
            guard !candidates.isEmpty else { return nil }
            if candidates.count == 1 { return candidates[0] }

            if !parentLower.isEmpty {
                let parentMatches = candidates.filter { records[$0].parentDirLower == parentLower }
                if parentMatches.count == 1 { return parentMatches[0] }
            }

            if !entry.title.isEmpty {
                let fTitle = TextMatch.folded(entry.title)
                let fArtist = TextMatch.folded(entry.artist)
                let extMatches = candidates.filter { recIdx in
                    let rec = records[recIdx]
                    guard rec.foldedTitle == fTitle else { return false }
                    if !fArtist.isEmpty {
                        return rec.foldedArtist == fArtist
                            || rec.foldedArtist.contains(fArtist)
                            || fArtist.contains(rec.foldedArtist)
                    }
                    return true
                }
                if extMatches.count == 1 { return extMatches[0] }
            }
            return nil
        }

        func matchLocal(_ entry: M3uEntry) -> Int? {
            guard !records.isEmpty else { return nil }
            let norm = entry.target.replacingOccurrences(of: "\\", with: "/")
            let isPosixAbs = norm.hasPrefix("/")
            let isWinAbs = isWindowsDrivePrefix(norm)

            // Tier 1: Exact / canonical / relative path match in memory.
            if isPosixAbs || isWinAbs {
                let cleaned = normalizeLexicalPath(norm)
                if let exact = byExactPath[cleaned] { return exact }
                if let lower = byLowerPath[cleaned.lowercased()] { return lower }
            } else {
                if let cleanBase {
                    let joined = normalizeLexicalPath(cleanBase + "/" + norm)
                    if let exact = byExactPath[joined] { return exact }
                    if let lower = byLowerPath[joined.lowercased()] { return lower }
                }
                var relClean = normalizeLexicalPath(norm)
                while relClean.hasPrefix("./") { relClean.removeFirst(2) }
                if !relClean.isEmpty && !relClean.hasPrefix("..") && relClean.contains("/") {
                    let exactSuffix = "/" + relClean
                    let lowerSuffix = exactSuffix.lowercased()
                    var exactMatches: [Int] = []
                    var lowerMatches: [Int] = []
                    for r in records.indices {
                        if records[r].cleanPath.hasSuffix(exactSuffix) {
                            exactMatches.append(r)
                        } else if records[r].lowerPath.hasSuffix(lowerSuffix) {
                            lowerMatches.append(r)
                        }
                    }
                    let parentLower = extractParentDir(relClean).lowercased()
                    if let picked = disambiguate(exactMatches, parentLower: parentLower, entry: entry) {
                        return picked
                    }
                    if let picked = disambiguate(lowerMatches, parentLower: parentLower, entry: entry) {
                        return picked
                    }
                }
            }

            // Tier 2: Filename match (with parent folder & #EXTINF disambiguation).
            let cleanForName = normalizeLexicalPath(norm)
            let fileName = extractFileName(cleanForName)
            let parentLower = extractParentDir(cleanForName).lowercased()
            if !fileName.isEmpty {
                if let candidates = byFileName[fileName],
                   let picked = disambiguate(candidates, parentLower: parentLower, entry: entry) {
                    return picked
                }
                if let candidates = byFileNameLower[fileName.lowercased()],
                   let picked = disambiguate(candidates, parentLower: parentLower, entry: entry) {
                    return picked
                }
            }

            // Tier 3: #EXTINF title + artist fallback (folded).
            if !entry.title.isEmpty {
                let fTitle = TextMatch.folded(entry.title)
                if !fTitle.isEmpty {
                    if !entry.artist.isEmpty {
                        let fArtist = TextMatch.folded(entry.artist)
                        if !fArtist.isEmpty {
                            if let exact = byFoldedArtistTitle[fArtist + "\0" + fTitle]?.first {
                                return exact
                            }
                            if let candidates = byFoldedTitle[fTitle] {
                                let artistMatches = candidates.filter { recIdx in
                                    let recArtist = records[recIdx].foldedArtist
                                    return !recArtist.isEmpty
                                        && (recArtist.contains(fArtist) || fArtist.contains(recArtist))
                                }
                                if artistMatches.count == 1 { return artistMatches[0] }
                            }
                        }
                    } else if let candidates = byFoldedTitle[fTitle], candidates.count == 1 {
                        return candidates[0]
                    }
                }
            }

            return nil
        }

        var result = M3uMatchResult()
        for entry in entries {
            switch entry.kind {
            case .youtubeTrack:
                result.youtubeEntries.append(entry)
                result.orderedMatches.append(.youtube(entry))
            case .spotifyTrack:
                result.spotifyEntries.append(entry)
                result.orderedMatches.append(.spotify(entry))
            case .unsupportedURL:
                result.unmatchedCount += 1
            case .localPath:
                if let recIdx = matchLocal(entry) {
                    let track = indexedLocalTracks[records[recIdx].trackIndex]
                    result.localTracks.append(track)
                    result.orderedMatches.append(.local(track))
                } else {
                    result.unmatchedCount += 1
                }
            }
        }
        return result
    }

    // MARK: - Formatting & Writing

    public static func formatM3u8(
        playlistName: String,
        tracks: [Track],
        localURL: (Track) -> URL?
    ) -> (data: Data, exportedCount: Int, skippedCount: Int) {
        var out = "#EXTM3U\n"
        let cleanName = sanitizeLine(playlistName, maxChars: maxPlaylistNameChars)
        if !cleanName.isEmpty {
            out += "#PLAYLIST:\(cleanName)\n"
        }

        var exported = 0
        var skipped = 0
        for track in tracks {
            guard let loc = exportLocation(for: track, localURL: localURL) else {
                skipped += 1
                continue
            }
            let durationSeconds = track.durationMs > 0 ? (track.durationMs + 500) / 1000 : -1
            let artist = sanitizeLine(track.artist, maxChars: 256)
            let title = sanitizeLine(track.title, maxChars: 256)
            let display: String
            if !artist.isEmpty && !title.isEmpty {
                display = "\(artist) - \(title)"
            } else if !title.isEmpty {
                display = title
            } else if !artist.isEmpty {
                display = artist
            } else {
                let stem = sanitizeLine(URL(fileURLWithPath: loc).deletingPathExtension().lastPathComponent, maxChars: 256)
                display = stem.isEmpty ? loc : stem
            }
            out += "#EXTINF:\(durationSeconds),\(display)\n"
            out += "\(loc)\n"
            exported += 1
        }
        return (Data(out.utf8), exported, skipped)
    }

    public static func writeM3u8(
        to url: URL,
        playlistName: String,
        tracks: [Track],
        localURL: (Track) -> URL?
    ) -> (ok: Bool, exportedCount: Int, skippedCount: Int, error: String?) {
        guard url.isFileURL else {
            return (false, 0, 0, tr("Could not write the playlist file."))
        }
        let formatted = formatM3u8(playlistName: playlistName, tracks: tracks, localURL: localURL)
        guard formatted.exportedCount > 0 else {
            return (false, 0, formatted.skippedCount, tr("No exportable tracks in this playlist."))
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try formatted.data.write(to: url, options: .atomic)
            return (true, formatted.exportedCount, formatted.skippedCount, nil)
        } catch {
            return (false, formatted.exportedCount, formatted.skippedCount, tr("Could not write the playlist file."))
        }
    }

    // MARK: - Private Helpers

    private static func isControlOrLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return v < 0x20 || v == 0x7F || v == 0x2028 || v == 0x2029
    }

    private static func isWindowsDrivePrefix(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 3 else { return false }
        let c0 = bytes[0]
        let isLetter = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
        return isLetter && bytes[1] == 0x3A && (bytes[2] == 0x2F || bytes[2] == 0x5C)
    }

    private static func hasNonFileURLScheme(_ line: String) -> Bool {
        if isWindowsDrivePrefix(line) { return false }
        if let range = line.range(of: "://") {
            let scheme = line[..<range.lowerBound]
            if !scheme.isEmpty,
               let first = scheme.unicodeScalars.first,
               ((first.value >= 0x41 && first.value <= 0x5A) || (first.value >= 0x61 && first.value <= 0x7A)),
               scheme.unicodeScalars.allSatisfy({ v in
                   let x = v.value
                   return (x >= 0x41 && x <= 0x5A) || (x >= 0x61 && x <= 0x7A)
                       || (x >= 0x30 && x <= 0x39) || x == 0x2B || x == 0x2D || x == 0x2E
               }) {
                return true
            }
        }
        let lower = line.lowercased()
        let bareSchemes = ["http:", "https:", "ftp:", "rtsp:", "rtmp:", "mms:", "data:",
                           "javascript:", "mailto:", "spotify:", "youtube:", "ytm:"]
        return bareSchemes.contains { lower.hasPrefix($0) }
    }

    private static func parseYouTubeTrackID(_ line: String) -> String? {
        if let direct = YouTubeMusicLink.parse(line) {
            return direct.kind == .track ? direct.id : nil
        }

        let lower = line.lowercased()
        if lower.hasPrefix("ytm:") {
            var rest = String(line.dropFirst(4))
            if rest.lowercased().hasPrefix("track:") {
                rest = String(rest.dropFirst(6))
            }
            if let parsed = YouTubeMusicLink.parse("youtube:track:" + rest), parsed.kind == .track {
                return parsed.id
            }
            return nil
        }

        guard var components = URLComponents(string: line),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              var host = components.host?.lowercased() else {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = components.port, port != defaultPort { return nil }
        if host == "m.youtube.com" { host = "www.youtube.com" }
        guard host == "music.youtube.com" || host == "www.youtube.com"
                || host == "youtube.com" || host == "youtu.be" else {
            return nil
        }
        components.scheme = "https"
        components.host = host
        components.port = nil
        guard let normalized = components.string,
              let parsed = YouTubeMusicLink.parse(normalized),
              parsed.kind == .track else {
            return nil
        }
        return parsed.id
    }

    /// Returns `.some(trackID)` for a Spotify track, `.some(nil)` for another Spotify entity
    /// (album/artist/playlist), and `nil` when `line` is not a Spotify link.
    private static func parseSpotifyLink(_ line: String) -> String?? {
        func isValidSpotifyID(_ id: String) -> Bool {
            let bytes = Array(id.utf8)
            guard bytes.count >= 22 else { return false }
            return bytes.allSatisfy { b in
                (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
            }
        }
        let kinds: Set<String> = ["track", "album", "playlist", "artist"]
        if line.hasPrefix("spotify:") {
            let parts = line.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let kind = String(parts[1])
            let id = String(parts[2])
            guard kinds.contains(kind), isValidSpotifyID(id) else { return nil }
            return .some(kind == "track" ? id : nil)
        }
        guard let components = URLComponents(string: line),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.host == "open.spotify.com" else {
            return nil
        }
        var segments = components.path.split(separator: "/").map(String.init)
        if let first = segments.first, first.hasPrefix("intl-") {
            segments.removeFirst()
        }
        guard segments.count == 2, kinds.contains(segments[0]), isValidSpotifyID(segments[1]) else {
            return nil
        }
        return .some(segments[0] == "track" ? segments[1] : nil)
    }

    private static func decodeLocalFileURL(_ line: String) -> String? {
        guard !line.unicodeScalars.contains(where: isControlOrLineBreak) else { return nil }
        let candidate: URL
        if let direct = URL(string: line) {
            candidate = direct
        } else if let encoded = URL(string: line.replacingOccurrences(of: " ", with: "%20")) {
            candidate = encoded
        } else {
            return nil
        }
        guard candidate.isFileURL, candidate.query == nil, candidate.fragment == nil else {
            return nil
        }
        if let host = candidate.host, !host.isEmpty, host.lowercased() != "localhost" {
            return nil
        }
        let path = candidate.path
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        return path
    }

    private static func parseExtInf(_ rest: String) -> (durationMs: Int, artist: String, title: String) {
        let head: Substring
        let tail: Substring
        if let comma = rest.firstIndex(of: ",") {
            head = rest[..<comma].trimmingCharacters(in: .whitespacesAndNewlines)[...]
            tail = rest[rest.index(after: comma)...]
        } else {
            head = rest.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            tail = ""
        }

        let durationToken = head.prefix(while: { !$0.isWhitespace })
        var durationMs = 0
        if let seconds = Double(durationToken), seconds.isFinite, seconds > 0 {
            let clamped = min(seconds, maxDurationSeconds)
            durationMs = Int((clamped * 1000.0).rounded())
        }

        let display = sanitizeLine(String(tail), maxChars: 512)
        guard !display.isEmpty else { return (durationMs, "", "") }

        if let range = display.range(of: " - "), range.lowerBound > display.startIndex {
            let left = display[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = display[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty && !right.isEmpty {
                return (durationMs, left, right)
            }
        }
        return (durationMs, "", display)
    }

    /// Purely lexical path normalization (never accesses the filesystem).
    private static func normalizeLexicalPath(_ raw: String) -> String {
        let slashed = raw.replacingOccurrences(of: "\\", with: "/")
        var prefix = ""
        var body = slashed[...]
        if isWindowsDrivePrefix(slashed) {
            prefix = String(slashed.prefix(3))
            body = slashed.dropFirst(3)
        } else if slashed.hasPrefix("/") {
            prefix = "/"
            body = slashed.dropFirst()
        }
        let isAbsolute = !prefix.isEmpty

        var stack: [Substring] = []
        for part in body.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if let last = stack.last, last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
            } else {
                stack.append(part)
            }
        }
        if stack.isEmpty {
            return isAbsolute ? (prefix == "/" ? "/" : String(prefix.dropLast())) : "."
        }
        return prefix + stack.joined(separator: "/")
    }

    private static func extractFileName(_ normalizedPath: String) -> String {
        let name: Substring
        if let slash = normalizedPath.lastIndex(of: "/") {
            name = normalizedPath[normalizedPath.index(after: slash)...]
        } else {
            name = normalizedPath[...]
        }
        if name.isEmpty || name == "." || name == ".." { return "" }
        return String(name)
    }

    private static func extractParentDir(_ normalizedPath: String) -> String {
        guard let slash = normalizedPath.lastIndex(of: "/"), slash > normalizedPath.startIndex else {
            return ""
        }
        let before = normalizedPath[..<slash]
        let parent: Substring
        if let prev = before.lastIndex(of: "/") {
            parent = before[before.index(after: prev)...]
        } else {
            parent = before
        }
        if parent.isEmpty || parent == "." || parent == ".." || parent.hasSuffix(":") {
            return ""
        }
        return String(parent)
    }

    private static func exportLocation(for track: Track, localURL: (Track) -> URL?) -> String? {
        if track.isLocalFile {
            guard let path = localURL(track)?.path, !path.isEmpty,
                  !path.unicodeScalars.contains(where: isControlOrLineBreak) else {
                return nil
            }
            return path
        }
        if let share = YouTubeMusicLink.shareURL(for: track)?.absoluteString, !share.isEmpty {
            return share
        }
        return nil
    }
}
