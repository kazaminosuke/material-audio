// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QHash>
#include <QJsonArray>
#include <QString>

#include "../../ai/tifa/inference.h"

namespace tifa {
QByteArray verified(const QString &path, qint64 size, const char *digest);

struct Range {
    qsizetype at, length, first, after;
};
struct Line {
    QList<Range> words, morae;
};
struct Text {
    QJsonArray phones;
    QList<Line> lines;
    QJsonArray project(const QJsonArray &spans) const;
};
struct Dictionaries {
    QHash<QString, QString> kana, english;
    Text parse(const QJsonArray &lines) const;
};
Dictionaries loadDictionaries(const QString &dir);
void testLyrics();
} // namespace tifa
