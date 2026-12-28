/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

#pragma once

#include "spotify/SpotifyTypes.h"

#include <QByteArray>
#include <QList>
#include <QString>

namespace swiftify {

/// One parsed location line from an M3U / M3U8 playlist, paired with any
/// preceding `#EXTINF` metadata.
struct M3uEntry {
    enum class Kind {
        LocalPath,
        YouTubeTrack,
        SpotifyTrack,
        UnsupportedUrl,
    };

    Kind kind = Kind::LocalPath;
    /// Trimmed location string as it appeared in the playlist.
    QString rawLocation;
    /// Decoded path for LocalPath, or validated track ID for YouTubeTrack / SpotifyTrack.
    QString target;
    /// Optional title parsed from `#EXTINF`.
    QString title;
    /// Optional artist parsed from `#EXTINF` (`Artist - Title`) or `#EXTART`.
    QString artist;
    /// Duration in milliseconds from `#EXTINF` (0 when missing or negative).
    int durationMs = 0;

    bool operator==(const M3uEntry &) const = default;
};

struct M3uDocument {
    QString playlistName;
    QList<M3uEntry> entries;
    bool extended = false;
    bool truncated = false;
    QString error;

    bool isValid() const { return error.isEmpty(); }
};

struct M3uMatchResult {
    QList<Song> localSongs;
    QList<M3uEntry> youtubeEntries;
    QList<M3uEntry> spotifyEntries;
    int unmatchedCount = 0;
};

namespace m3u {

inline constexpr qint64 kMaxFileBytes = 4 * 1024 * 1024; // 4 MiB
inline constexpr int kMaxEntries = 5000;
inline constexpr int kMaxLineChars = 8192;
inline constexpr int kMaxPlaylistNameChars = 200;

/// Parse UTF-8 M3U / M3U8 bytes with strict size, UTF-8, and entry count bounds.
M3uDocument parseBytes(const QByteArray &data, const QString &fallbackName = {});

/// Read and parse a local `.m3u` / `.m3u8` file with bounded I/O (`<= kMaxFileBytes`).
M3uDocument parseFile(const QString &filePath);

/// Match parsed entries strictly against already-indexed local songs in memory.
/// Never opens, stats, or reads files from disk for entry paths.
M3uMatchResult matchEntries(const QList<M3uEntry> &entries,
                            const QList<Song> &indexedLocalSongs,
                            const QString &baseDirectory = {});

/// Serialize a playlist as clean UTF-8 `#EXTM3U` / `#PLAYLIST:` / `#EXTINF:`.
/// Strips newlines and control characters to prevent directive injection.
QByteArray formatM3u8(const QString &playlistName,
                      const QList<Song> &songs,
                      int *exportedCount = nullptr,
                      int *skippedCount = nullptr);

/// Atomically write UTF-8 M3U8 to `filePath` via `QSaveFile`.
bool writeM3u8File(const QString &filePath,
                   const QString &playlistName,
                   const QList<Song> &songs,
                   int *exportedCount = nullptr,
                   int *skippedCount = nullptr,
                   QString *error = nullptr);

/// Produce a safe `.m3u8` filename for a playlist title.
QString suggestedFilename(const QString &playlistName);

/// Remove control characters and line breaks from a single-line M3U field.
QString sanitizeLine(const QString &text, int maxChars = 512);

} // namespace m3u
} // namespace swiftify
