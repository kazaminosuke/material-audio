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

#include <QString>
#include <QStringList>

#include <functional>

namespace swiftify::paths {

/// the folder the app keeps its own files in, under the system's config, data
/// and cache folders. Swiftify kept them under "Swiftify"; they are copied
/// across once by migrateLegacyStorage(), and the old ones are left as they
/// were. see docs/rename-survey-ja.md.
inline constexpr auto kStorageName = "material-audio";
inline constexpr auto kLegacyStorageName = "Swiftify";

/// $XDG_DATA_HOME/material-audio, created on first use: what the app keeps of
/// the person's, such as their local playlists. while Swiftify's folder is
/// there and could not be copied yet, that one.
QString dataDirectory();
/// $XDG_CACHE_HOME/material-audio (or Swiftify's, as above), for artwork and
/// other things safe to delete.
QString cacheDirectory();
/// <data>/logs, for diagnostic output. kept for the whole run once asked, so a
/// run that started logging into Swiftify's folder goes on showing that one.
QString logDirectory();
/// <data>/logs/material-audio.log
QString logFilePath();
/// the settings file: ~/.config/material-audio/material-audio.ini (on Windows
/// %APPDATA%\material-audio\material-audio.ini), or Swiftify's own file while
/// it could not be copied yet.
QString settingsFilePath();

/// `current` when it is there or `legacy` is not, else `legacy`: what is read
/// and written never moves to an empty new folder while the old one has data.
QString resolved(const QString &legacy, const QString &current);

enum class Migration {
    NothingToCopy, ///< no legacy folder
    AlreadyThere,  ///< the new folder is there: never written over
    Copied,        ///< the legacy folder was copied, and left as it was
    Failed,        ///< nothing new was left behind; the legacy folder stays in use
};

/// copies the folder `legacy` to `target` when `target` is not there yet: into
/// a hidden folder beside `target`, which is renamed to `target` only once
/// everything is in it. `legacy` is only read. `beforeCommit`, given the copy,
/// can adjust it (or return false to give up) before the rename.
Migration copyLegacyDirectory(const QString &legacy, const QString &target,
                              const std::function<bool(const QString &staging)> &beforeCommit = {});

/// copies Swiftify's settings, data (with logs) and cache folders to Material
/// Audio's, each once, before anything of the app's reads them. call it once
/// the running copy is known to be the only one, so a Swiftify still running
/// is not copied halfway through. returns a line for each folder, also logged.
QStringList migrateLegacyStorage();

} // namespace swiftify::paths
