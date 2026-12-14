// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "playback/Lyrics.h"
#include <QJsonObject>

namespace swiftify::acousticLyrics {

enum class Status { Weak, CheckLargeMove, Disagree, Unchanged, Applied };

struct Correction {
    Status status = Status::Weak;
    Lyrics lyrics;
};

/// Accept supported rows from the ordinary guided inference. Only a large
/// move needs a second pass; its sampling shift is removed before comparison.
Correction assess(const Lyrics &source, const QList<int> &rows, const QJsonObject &first,
                  int durationMs, const QJsonObject &check = {}, int checkShiftMs = 0);

} // namespace swiftify::acousticLyrics
