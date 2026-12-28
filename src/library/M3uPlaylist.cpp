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

#include "library/M3uPlaylist.h"

#include "core/BoundedRead.h"
#include "library/SongQuery.h"
#include "spotify/SpotifyLink.h"
#include "youtube/YouTubeMusicLink.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStringDecoder>
#include <QUrl>

#include <algorithm>
#include <cmath>
#include <optional>

namespace swiftify::m3u {

namespace {

constexpr double kMaxDurationSeconds = 7.0 * 24.0 * 3600.0; // 7 days

QString trM3u(const char *source)
{
    return QCoreApplication::translate("M3uPlaylist", source);
}

bool isControlOrLineBreak(QChar ch)
{
    const char16_t u = ch.unicode();
    return u < 0x20 || u == 0x7F || u == 0x2028 || u == 0x2029;
}

bool isWindowsDrivePrefix(QStringView path)
{
    return path.size() >= 3
        && ((path[0] >= u'A' && path[0] <= u'Z') || (path[0] >= u'a' && path[0] <= u'z'))
        && path[1] == u':'
        && (path[2] == u'/' || path[2] == u'\\');
}

bool hasNonFileUrlScheme(const QString &line)
{
    if (isWindowsDrivePrefix(line)) return false;
    static const QRegularExpression schemeWithAuthority(QStringLiteral(R"(\A[A-Za-z][A-Za-z0-9+.-]*://)"));
    if (schemeWithAuthority.match(line).hasMatch()) return true;
    static const QRegularExpression bareScheme(
        QStringLiteral(R"(\A(?:http|https|ftp|rtsp|rtmp|mms|data|javascript|mailto|spotify|youtube|ytm):)"),
        QRegularExpression::CaseInsensitiveOption);
    return bareScheme.match(line).hasMatch();
}

std::optional<QString> parseYouTubeTrackId(const QString &line)
{
    if (const auto direct = parseYouTubeMusicLink(line)) {
        return direct->kind == YouTubeMusicLink::Kind::Track ? std::optional(direct->id) : std::nullopt;
    }

    // Compact `ytm:track:<id>` and `ytm:<id>` forms validated through YouTubeMusicLink.
    if (line.startsWith(QLatin1StringView("ytm:"), Qt::CaseInsensitive)) {
        QString rest = line.mid(4);
        if (rest.startsWith(QLatin1StringView("track:"), Qt::CaseInsensitive)) {
            rest = rest.mid(6);
        }
        const auto parsed = parseYouTubeMusicLink(QStringLiteral("youtube:track:") + rest);
        if (parsed && parsed->kind == YouTubeMusicLink::Kind::Track) {
            return parsed->id;
        }
        return std::nullopt;
    }

    // Handle mobile YouTube (`m.youtube.com`) and legacy `http://` links for known YouTube hosts,
    // strictly extracting only the validated 11-char track ID without performing any network access.
    const QUrl url(line, QUrl::StrictMode);
    if (!url.isValid() || url.authority().contains(u'@')) return std::nullopt;
    const QString scheme = url.scheme().toLower();
    if (scheme != QLatin1StringView("http") && scheme != QLatin1StringView("https")) return std::nullopt;
    const int defaultPort = scheme == QLatin1StringView("https") ? 443 : 80;
    if (url.port(defaultPort) != defaultPort) return std::nullopt;

    QString host = url.host().toLower();
    if (host == QLatin1StringView("m.youtube.com")) {
        host = QStringLiteral("www.youtube.com");
    }
    if (host != QLatin1StringView("music.youtube.com")
        && host != QLatin1StringView("www.youtube.com")
        && host != QLatin1StringView("youtube.com")
        && host != QLatin1StringView("youtu.be")) {
        return std::nullopt;
    }

    QUrl normalized = url;
    normalized.setScheme(QStringLiteral("https"));
    normalized.setHost(host);
    normalized.setPort(-1);
    const auto parsed = parseYouTubeMusicLink(normalized.toString(QUrl::FullyEncoded));
    if (parsed && parsed->kind == YouTubeMusicLink::Kind::Track) {
        return parsed->id;
    }
    return std::nullopt;
}

std::optional<QString> decodeLocalFileUrl(const QString &line)
{
    if (!line.startsWith(QLatin1StringView("file:"), Qt::CaseInsensitive)) return std::nullopt;
    for (const QChar ch : line) {
        if (isControlOrLineBreak(ch)) return std::nullopt;
    }
    QUrl url(line, QUrl::StrictMode);
    if (!url.isValid()) {
        // Real-world M3U exporters sometimes emit unescaped spaces in file:// URLs.
        url = QUrl(line, QUrl::TolerantMode);
    }
    if (!url.isValid() || !url.isLocalFile() || url.hasQuery() || url.hasFragment()) {
        return std::nullopt;
    }
    const QString host = url.host();
    if (!host.isEmpty() && host.compare(QLatin1StringView("localhost"), Qt::CaseInsensitive) != 0) {
        return std::nullopt;
    }
    const QString path = url.toLocalFile();
    if (path.isEmpty() || path.contains(u'\0')) return std::nullopt;
    return path;
}

void parseExtInf(QStringView rest, int &durationMs, QString &artist, QString &title)
{
    durationMs = 0;
    artist.clear();
    title.clear();

    const qsizetype comma = rest.indexOf(u',');
    const QStringView head = (comma >= 0 ? rest.left(comma) : rest).trimmed();
    const QStringView tail = comma >= 0 ? rest.mid(comma + 1) : QStringView {};

    // Duration is the leading number before any optional space-separated attributes.
    qsizetype numEnd = 0;
    while (numEnd < head.size() && !head[numEnd].isSpace()) {
        ++numEnd;
    }
    bool ok = false;
    const double seconds = head.left(numEnd).toDouble(&ok);
    if (ok && std::isfinite(seconds) && seconds > 0.0) {
        const double clamped = std::min(seconds, kMaxDurationSeconds);
        durationMs = static_cast<int>(std::llround(clamped * 1000.0));
    }

    const QString display = sanitizeLine(tail.toString(), 512);
    if (display.isEmpty()) return;

    const qsizetype sep = display.indexOf(QLatin1StringView(" - "));
    if (sep > 0) {
        const QString left = display.left(sep).trimmed();
        const QString right = display.mid(sep + 3).trimmed();
        if (!left.isEmpty() && !right.isEmpty()) {
            artist = left;
            title = right;
            return;
        }
    }
    title = display;
}

/// Purely lexical path normalization (never accesses the filesystem).
QString normalizeLexicalPath(const QString &raw)
{
    QString s = raw;
    s.replace(u'\\', u'/');
    return QDir::cleanPath(s);
}

QString extractFileName(const QString &normalizedPath)
{
    const qsizetype slash = normalizedPath.lastIndexOf(u'/');
    const QString name = slash >= 0 ? normalizedPath.mid(slash + 1) : normalizedPath;
    if (name == QLatin1StringView(".") || name == QLatin1StringView("..")) return {};
    return name;
}

QString extractParentDir(const QString &normalizedPath)
{
    const qsizetype slash = normalizedPath.lastIndexOf(u'/');
    if (slash <= 0) return {};
    const qsizetype prev = normalizedPath.lastIndexOf(u'/', slash - 1);
    const QString parent = prev >= 0 ? normalizedPath.mid(prev + 1, slash - prev - 1) : normalizedPath.left(slash);
    if (parent.isEmpty() || parent == QLatin1StringView(".") || parent == QLatin1StringView("..")
        || parent.endsWith(u':')) {
        return {};
    }
    return parent;
}

QString exportLocation(const Song &song)
{
    if (song.isLocalFile()) {
        const QString path = song.localPath();
        if (path.isEmpty()) return {};
        for (const QChar ch : path) {
            if (isControlOrLineBreak(ch)) return {};
        }
        return path;
    }
    if (song.isYoutubeMusic()) {
        return youtubeMusicShareLink(YouTubeMusicLink::Kind::Track, song.spotifyId());
    }
    if (song.uri.startsWith(QLatin1StringView("spotify:track:"))) {
        return song.shareUrl();
    }
    return {};
}

} // namespace

QString sanitizeLine(const QString &text, int maxChars)
{
    QString out;
    out.reserve(std::min<qsizetype>(text.size(), maxChars));
    bool lastSpace = true;
    for (const QChar ch : text) {
        if (ch == u'\r' || ch == u'\n' || ch == u'\t' || ch.unicode() == 0x2028 || ch.unicode() == 0x2029) {
            if (!lastSpace && out.size() < maxChars) {
                out.append(u' ');
                lastSpace = true;
            }
            continue;
        }
        if (isControlOrLineBreak(ch)) continue;
        if (ch.isSpace()) {
            if (!lastSpace && out.size() < maxChars) {
                out.append(u' ');
                lastSpace = true;
            }
            continue;
        }
        if (out.size() >= maxChars) break;
        out.append(ch);
        lastSpace = false;
    }
    while (!out.isEmpty() && out.back().isSpace()) {
        out.chop(1);
    }
    return out;
}

QString suggestedFilename(const QString &playlistName)
{
    QString stem = sanitizeLine(playlistName, 100);
    if (stem.endsWith(QLatin1StringView(".m3u8"), Qt::CaseInsensitive)) {
        stem.chop(5);
    } else if (stem.endsWith(QLatin1StringView(".m3u"), Qt::CaseInsensitive)) {
        stem.chop(4);
    }
    static const QRegularExpression unsafeChars(QStringLiteral(R"([/\\:*?"<>|])"));
    stem.replace(unsafeChars, QStringLiteral("-"));
    stem = stem.trimmed();
    while (stem.startsWith(u'.') || stem.startsWith(u'-')) {
        stem.remove(0, 1);
        stem = stem.trimmed();
    }
    while (stem.endsWith(u'.')) {
        stem.chop(1);
        stem = stem.trimmed();
    }
    if (stem.isEmpty()) {
        stem = QStringLiteral("playlist");
    }
    return stem + QStringLiteral(".m3u8");
}

M3uDocument parseBytes(const QByteArray &data, const QString &fallbackName)
{
    M3uDocument doc;
    if (data.size() > kMaxFileBytes) {
        doc.error = trM3u("Playlist file is too large.");
        return doc;
    }
    if (data.contains('\0')) {
        doc.error = trM3u("The playlist file is not valid UTF-8.");
        return doc;
    }

    QStringDecoder decoder(QStringDecoder::Utf8, QStringDecoder::Flag::Stateless);
    QString text = decoder.decode(data);
    if (decoder.hasError()) {
        doc.error = trM3u("The playlist file is not valid UTF-8.");
        return doc;
    }
    if (text.startsWith(QChar(0xFEFF))) {
        text.remove(0, 1);
    }

    int pendingDurationMs = 0;
    QString pendingArtist;
    QString pendingTitle;
    const auto clearPending = [&] {
        pendingDurationMs = 0;
        pendingArtist.clear();
        pendingTitle.clear();
    };

    const qsizetype len = text.size();
    qsizetype pos = 0;
    while (pos < len) {
        qsizetype end = pos;
        while (end < len && text[end] != u'\n' && text[end] != u'\r') {
            ++end;
        }
        const qsizetype lineLen = end - pos;
        const QStringView rawLine = QStringView(text).mid(pos, std::min<qsizetype>(lineLen, kMaxLineChars + 1));
        // Advance past \r\n, \n, or \r
        if (end < len) {
            if (text[end] == u'\r' && end + 1 < len && text[end + 1] == u'\n') {
                pos = end + 2;
            } else {
                pos = end + 1;
            }
        } else {
            pos = len;
        }

        if (lineLen > kMaxLineChars) {
            clearPending();
            continue;
        }

        const QString line = rawLine.trimmed().toString();
        if (line.isEmpty()) {
            continue;
        }

        if (line.startsWith(u'#')) {
            if (line.compare(QLatin1StringView("#EXTM3U"), Qt::CaseInsensitive) == 0
                || line.startsWith(QLatin1StringView("#EXTM3U "), Qt::CaseInsensitive)
                || line.startsWith(QLatin1StringView("#EXTM3U\t"), Qt::CaseInsensitive)) {
                doc.extended = true;
            } else if (line.startsWith(QLatin1StringView("#PLAYLIST:"), Qt::CaseInsensitive)) {
                if (doc.playlistName.isEmpty()) {
                    doc.playlistName = sanitizeLine(line.mid(10), kMaxPlaylistNameChars);
                }
            } else if (line.startsWith(QLatin1StringView("#EXTINF:"), Qt::CaseInsensitive)) {
                parseExtInf(QStringView(line).mid(8), pendingDurationMs, pendingArtist, pendingTitle);
            } else if (line.startsWith(QLatin1StringView("#EXTART:"), Qt::CaseInsensitive)) {
                if (pendingArtist.isEmpty()) {
                    pendingArtist = sanitizeLine(line.mid(8), 256);
                }
            }
            continue;
        }

        if (doc.entries.size() >= kMaxEntries) {
            doc.truncated = true;
            break;
        }

        M3uEntry entry;
        entry.rawLocation = line;
        entry.title = pendingTitle;
        entry.artist = pendingArtist;
        entry.durationMs = pendingDurationMs;
        clearPending();

        if (const auto ytId = parseYouTubeTrackId(line)) {
            entry.kind = M3uEntry::Kind::YouTubeTrack;
            entry.target = *ytId;
        } else if (const auto sp = parseSpotifyLink(line)) {
            if (sp->kind == SpotifyLink::Kind::Track) {
                entry.kind = M3uEntry::Kind::SpotifyTrack;
                entry.target = sp->id;
            } else {
                entry.kind = M3uEntry::Kind::UnsupportedUrl;
            }
        } else if (line.startsWith(QLatin1StringView("file:"), Qt::CaseInsensitive)) {
            if (const auto localPath = decodeLocalFileUrl(line)) {
                entry.kind = M3uEntry::Kind::LocalPath;
                entry.target = *localPath;
            } else {
                entry.kind = M3uEntry::Kind::UnsupportedUrl;
            }
        } else if (hasNonFileUrlScheme(line)) {
            entry.kind = M3uEntry::Kind::UnsupportedUrl;
        } else {
            entry.kind = M3uEntry::Kind::LocalPath;
            entry.target = line;
        }

        doc.entries.append(std::move(entry));
    }

    if (doc.playlistName.isEmpty()) {
        doc.playlistName = sanitizeLine(fallbackName, kMaxPlaylistNameChars);
    }
    return doc;
}

M3uDocument parseFile(const QString &filePath)
{
    M3uDocument doc;
    if (filePath.isEmpty() || filePath.contains(u'\0')) {
        doc.error = trM3u("Could not read the playlist file.");
        return doc;
    }
    const QFileInfo info(filePath);
    if (!info.exists() || !info.isFile()) {
        doc.error = trM3u("Could not read the playlist file.");
        return doc;
    }
    if (info.size() > kMaxFileBytes) {
        doc.error = trM3u("Playlist file is too large.");
        return doc;
    }
    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly)) {
        doc.error = trM3u("Could not read the playlist file.");
        return doc;
    }
    const auto data = readBounded(file, kMaxFileBytes);
    if (!data) {
        doc.error = file.size() > kMaxFileBytes
            ? trM3u("Playlist file is too large.")
            : trM3u("Could not read the playlist file.");
        return doc;
    }
    return parseBytes(*data, info.completeBaseName());
}

M3uMatchResult matchEntries(const QList<M3uEntry> &entries,
                            const QList<Song> &indexedLocalSongs,
                            const QString &baseDirectory)
{
    struct IndexedRecord {
        int songIndex = -1;
        QString cleanPath;
        QString lowerPath;
        QString parentDirLower;
        QString foldedTitle;
        QString foldedArtist;
    };

    QList<IndexedRecord> records;
    records.reserve(indexedLocalSongs.size());

    QHash<QString, int> byExactPath;
    QHash<QString, int> byLowerPath;
    QHash<QString, QList<int>> byFileName;
    QHash<QString, QList<int>> byFileNameLower;
    QHash<QString, QList<int>> byFoldedArtistTitle;
    QHash<QString, QList<int>> byFoldedTitle;

    byExactPath.reserve(indexedLocalSongs.size());
    byLowerPath.reserve(indexedLocalSongs.size());

    for (int i = 0; i < indexedLocalSongs.size(); ++i) {
        const Song &song = indexedLocalSongs.at(i);
        if (!song.isLocalFile()) continue;
        const QString rawPath = song.localPath();
        if (rawPath.isEmpty()) continue;

        const QString clean = normalizeLexicalPath(rawPath);
        const QString lower = clean.toLower();
        const QString fileName = extractFileName(clean);
        const QString parentLower = extractParentDir(clean).toLower();
        const QString fTitle = textmatch::folded(song.name);
        const QString fArtist = textmatch::folded(song.artists);

        const int recIdx = int(records.size());
        records.append({i, clean, lower, parentLower, fTitle, fArtist});

        byExactPath.insert(clean, recIdx);
        if (!byLowerPath.contains(lower)) {
            byLowerPath.insert(lower, recIdx);
        }
        if (!fileName.isEmpty()) {
            byFileName[fileName].append(recIdx);
            byFileNameLower[fileName.toLower()].append(recIdx);
        }
        if (!fTitle.isEmpty()) {
            byFoldedTitle[fTitle].append(recIdx);
            if (!fArtist.isEmpty()) {
                byFoldedArtistTitle[fArtist + u'\0' + fTitle].append(recIdx);
            }
        }
    }

    const QString cleanBase = baseDirectory.isEmpty() ? QString {} : normalizeLexicalPath(baseDirectory);

    const auto disambiguate = [&](const QList<int> &candidates, const QString &parentLower,
                                  const M3uEntry &entry) -> int {
        if (candidates.isEmpty()) return -1;
        if (candidates.size() == 1) return candidates.first();

        if (!parentLower.isEmpty()) {
            int match = -1;
            int count = 0;
            for (int recIdx : candidates) {
                if (records.at(recIdx).parentDirLower == parentLower) {
                    match = recIdx;
                    ++count;
                }
            }
            if (count == 1) return match;
        }

        if (!entry.title.isEmpty()) {
            const QString fTitle = textmatch::folded(entry.title);
            const QString fArtist = textmatch::folded(entry.artist);
            int match = -1;
            int count = 0;
            for (int recIdx : candidates) {
                const IndexedRecord &rec = records.at(recIdx);
                if (rec.foldedTitle != fTitle) continue;
                if (!fArtist.isEmpty() && rec.foldedArtist != fArtist
                    && !rec.foldedArtist.contains(fArtist) && !fArtist.contains(rec.foldedArtist)) {
                    continue;
                }
                match = recIdx;
                ++count;
            }
            if (count == 1) return match;
        }
        return -1;
    };

    const auto matchLocalEntry = [&](const M3uEntry &entry) -> int {
        if (records.isEmpty()) return -1;

        QString norm = entry.target;
        norm.replace(u'\\', u'/');
        const bool isPosixAbs = norm.startsWith(u'/');
        const bool isWinAbs = isWindowsDrivePrefix(norm);

        // Tier 1: Exact / canonical / relative path match (strictly in memory against indexed tracks).
        if (isPosixAbs || isWinAbs) {
            const QString cleaned = QDir::cleanPath(norm);
            if (const auto it = byExactPath.constFind(cleaned); it != byExactPath.cend()) {
                return it.value();
            }
            if (const auto it = byLowerPath.constFind(cleaned.toLower()); it != byLowerPath.cend()) {
                return it.value();
            }
        } else {
            if (!cleanBase.isEmpty()) {
                const QString joined = QDir::cleanPath(cleanBase + u'/' + norm);
                if (const auto it = byExactPath.constFind(joined); it != byExactPath.cend()) {
                    return it.value();
                }
                if (const auto it = byLowerPath.constFind(joined.toLower()); it != byLowerPath.cend()) {
                    return it.value();
                }
            }
            // Relative multi-segment suffix match (for playlists moved across roots).
            QString relClean = QDir::cleanPath(norm);
            while (relClean.startsWith(QLatin1StringView("./"))) {
                relClean.remove(0, 2);
            }
            if (!relClean.isEmpty() && !relClean.startsWith(QLatin1StringView("..")) && relClean.contains(u'/')) {
                const QString exactSuffix = QStringLiteral("/") + relClean;
                const QString lowerSuffix = exactSuffix.toLower();
                QList<int> exactMatches;
                QList<int> lowerMatches;
                for (int r = 0; r < records.size(); ++r) {
                    if (records.at(r).cleanPath.endsWith(exactSuffix)) {
                        exactMatches.append(r);
                    } else if (records.at(r).lowerPath.endsWith(lowerSuffix)) {
                        lowerMatches.append(r);
                    }
                }
                const QString parentLower = extractParentDir(relClean).toLower();
                if (!exactMatches.isEmpty()) {
                    if (const int picked = disambiguate(exactMatches, parentLower, entry); picked >= 0) return picked;
                }
                if (!lowerMatches.isEmpty()) {
                    if (const int picked = disambiguate(lowerMatches, parentLower, entry); picked >= 0) return picked;
                }
            }
        }

        // Tier 2: Filename match (with parent folder & #EXTINF disambiguation).
        const QString cleanForName = QDir::cleanPath(norm);
        const QString fileName = extractFileName(cleanForName);
        const QString parentLower = extractParentDir(cleanForName).toLower();
        if (!fileName.isEmpty()) {
            if (const auto it = byFileName.constFind(fileName); it != byFileName.cend()) {
                if (const int picked = disambiguate(it.value(), parentLower, entry); picked >= 0) return picked;
            }
            if (const auto it = byFileNameLower.constFind(fileName.toLower()); it != byFileNameLower.cend()) {
                if (const int picked = disambiguate(it.value(), parentLower, entry); picked >= 0) return picked;
            }
        }

        // Tier 3: #EXTINF title + artist fallback (folded).
        if (!entry.title.isEmpty()) {
            const QString fTitle = textmatch::folded(entry.title);
            if (!fTitle.isEmpty()) {
                if (!entry.artist.isEmpty()) {
                    const QString fArtist = textmatch::folded(entry.artist);
                    if (!fArtist.isEmpty()) {
                        if (const auto it = byFoldedArtistTitle.constFind(fArtist + u'\0' + fTitle);
                            it != byFoldedArtistTitle.cend() && !it.value().isEmpty()) {
                            return it.value().first();
                        }
                        if (const auto titleIt = byFoldedTitle.constFind(fTitle); titleIt != byFoldedTitle.cend()) {
                            int match = -1;
                            int count = 0;
                            for (int recIdx : titleIt.value()) {
                                const QString &recArtist = records.at(recIdx).foldedArtist;
                                if (!recArtist.isEmpty()
                                    && (recArtist.contains(fArtist) || fArtist.contains(recArtist))) {
                                    match = recIdx;
                                    ++count;
                                }
                            }
                            if (count == 1) return match;
                        }
                    }
                } else {
                    if (const auto it = byFoldedTitle.constFind(fTitle);
                        it != byFoldedTitle.cend() && it.value().size() == 1) {
                        return it.value().first();
                    }
                }
            }
        }

        return -1;
    };

    M3uMatchResult result;
    for (const M3uEntry &entry : entries) {
        switch (entry.kind) {
        case M3uEntry::Kind::YouTubeTrack:
            result.youtubeEntries.append(entry);
            break;
        case M3uEntry::Kind::SpotifyTrack:
            result.spotifyEntries.append(entry);
            break;
        case M3uEntry::Kind::UnsupportedUrl:
            ++result.unmatchedCount;
            break;
        case M3uEntry::Kind::LocalPath: {
            const int recIdx = matchLocalEntry(entry);
            if (recIdx >= 0) {
                result.localSongs.append(indexedLocalSongs.at(records.at(recIdx).songIndex).freshInstance());
            } else {
                ++result.unmatchedCount;
            }
            break;
        }
        }
    }
    return result;
}

QByteArray formatM3u8(const QString &playlistName,
                      const QList<Song> &songs,
                      int *exportedCount,
                      int *skippedCount)
{
    QString out = QStringLiteral("#EXTM3U\n");
    const QString cleanName = sanitizeLine(playlistName, kMaxPlaylistNameChars);
    if (!cleanName.isEmpty()) {
        out += QStringLiteral("#PLAYLIST:") + cleanName + u'\n';
    }

    int exported = 0;
    int skipped = 0;
    for (const Song &song : songs) {
        const QString loc = exportLocation(song);
        if (loc.isEmpty()) {
            ++skipped;
            continue;
        }
        const int durationSeconds = song.durationMs > 0
            ? int((qint64(song.durationMs) + 500) / 1000)
            : -1;
        const QString artist = sanitizeLine(song.artists, 256);
        const QString title = sanitizeLine(song.name, 256);
        QString display;
        if (!artist.isEmpty() && !title.isEmpty()) {
            display = artist + QStringLiteral(" - ") + title;
        } else if (!title.isEmpty()) {
            display = title;
        } else if (!artist.isEmpty()) {
            display = artist;
        } else {
            display = sanitizeLine(QFileInfo(loc).completeBaseName(), 256);
            if (display.isEmpty()) display = loc;
        }
        out += QStringLiteral("#EXTINF:") + QString::number(durationSeconds) + u',' + display + u'\n';
        out += loc + u'\n';
        ++exported;
    }

    if (exportedCount) *exportedCount = exported;
    if (skippedCount) *skippedCount = skipped;
    return out.toUtf8();
}

bool writeM3u8File(const QString &filePath,
                   const QString &playlistName,
                   const QList<Song> &songs,
                   int *exportedCount,
                   int *skippedCount,
                   QString *error)
{
    if (filePath.isEmpty() || filePath.contains(u'\0')) {
        if (error) *error = trM3u("Could not write the playlist file.");
        return false;
    }
    int exported = 0;
    int skipped = 0;
    const QByteArray bytes = formatM3u8(playlistName, songs, &exported, &skipped);
    if (exportedCount) *exportedCount = exported;
    if (skippedCount) *skippedCount = skipped;
    if (exported == 0) {
        if (error) *error = trM3u("No exportable tracks in this playlist.");
        return false;
    }
    QSaveFile file(filePath);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.commit()) {
        if (error) *error = trM3u("Could not write the playlist file.");
        return false;
    }
    return true;
}

} // namespace swiftify::m3u
