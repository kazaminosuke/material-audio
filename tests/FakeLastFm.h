// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "stats/LastFm.h"

#include <QJsonDocument>
#include <QJsonObject>

namespace swiftify {

/// Stands in for lastfm.rs and the keyring: answers what a test laid out, and
/// keeps what it was asked. Nothing leaves the process.
struct FakeLastFm {
    QList<QJsonObject> asked;
    /// by operation. {"error": word} fails with it; the last one stays
    QHash<QString, QList<QJsonObject>> answers;
    QByteArray kept;
    int reads = 0;
    bool locked = false;

    LastFm::Send send()
    {
        return [this](QByteArray json) -> QCoro::Task<QByteArray> {
            const auto request = QJsonDocument::fromJson(json).object();
            asked.append(request);
            auto &waiting = answers[request.value(QLatin1StringView("operation")).toString()];
            const auto answer = waiting.isEmpty() ? QJsonObject {} : waiting.size() > 1 ? waiting.takeFirst() : waiting.first();
            if (const auto error = answer.value(QLatin1StringView("error")).toString(); !error.isEmpty()) {
                throw SpotifyError(SpotifyError::Kind::Core, error);
            }
            co_return QJsonDocument(answer).toJson(QJsonDocument::Compact);
        };
    }
    LastFm::Vault vault()
    {
        return {
            [this]() -> QCoro::Task<LastFm::Vault::Result> {
                ++reads;
                co_return LastFm::Vault::Result {!locked, locked ? QByteArray {} : kept};
            },
            [this](QByteArray secret) -> QCoro::Task<bool> {
                if (!locked) kept = secret;
                co_return !locked;
            },
        };
    }
    QStringList operations() const
    {
        QStringList names;
        for (const auto &request : asked) names.append(request.value(QLatin1StringView("operation")).toString());
        return names;
    }
    QJsonObject last(const QString &operation) const
    {
        for (qsizetype index = asked.size() - 1; index >= 0; --index) {
            if (asked[index].value(QLatin1StringView("operation")).toString() == operation) return asked[index];
        }
        return {};
    }
};

} // namespace swiftify
