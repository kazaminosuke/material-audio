// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QHash>
#include <QJsonArray>
#include <QString>

namespace tifa {
constexpr int maxSeconds = 30;
constexpr int maxPhones = 512;
void require(bool ok, const char *message);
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
QByteArray upsample(const QByteArray &pcm);
void testLyrics();
} // namespace tifa
