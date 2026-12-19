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

#include "ai/AiHelper.h"

#include <QCoroSignal>
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QPointer>
#include <QProcessEnvironment>

#ifdef Q_OS_LINUX
#include <sys/stat.h>
#endif

#include <algorithm>
#include <utility>

namespace swiftify {

namespace {

/// how long it is kept, with its model loaded, after the last job
constexpr int kIdleMs = 45'000;
/// no line it says is as long as this
constexpr qsizetype kMostRead = 8 * 1024 * 1024;

} // namespace

AiHelper::AiHelper(QString program, QObject *parent)
    : QObject(parent)
    , m_program(std::move(program))
{
    m_idle.setSingleShot(true);
    connect(&m_idle, &QTimer::timeout, this, &AiHelper::retireIdle);
    m_process.setProcessChannelMode(QProcess::ForwardedErrorChannel);
    connect(&m_process, &QProcess::readyReadStandardOutput, this, &AiHelper::read);
    connect(&m_process, &QProcess::finished, this, &AiHelper::ended);
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) ended();
    });
}

AiHelper::~AiHelper()
{
    m_process.disconnect(this);
    m_process.kill();
    m_process.waitForFinished(1000);
    // Nothing will answer these now. A caller left awaiting would never
    // finish (nor free its frame), so wake each as cancelled, as RustCore
    // does; run() refuses anything asked for meanwhile.
    m_program.clear();
    m_idle.stop();
    std::deque<std::shared_ptr<AiJob>> abandoned = std::exchange(m_waiting, {});
    if (auto job = std::exchange(m_job, {})) abandoned.push_front(std::move(job));
    for (const auto &job : abandoned) {
        job->abandoned = true;
        emit job->finished(false, {});
    }
}

QString AiHelper::find()
{
#ifdef Q_OS_WIN
    const QString name = QStringLiteral("swiftify-ai.exe");
#else
    const QString name = QStringLiteral("swiftify-ai");
#endif
    const QDir here(QCoreApplication::applicationDirPath());
    QStringList places{here.filePath(name), here.filePath(QStringLiteral("../lib/swiftify/") + name),
                       here.filePath(QStringLiteral("../libexec/swiftify/") + name)};
    if (const QString given = qEnvironmentVariable("SWIFTIFY_AI_HELPER"); !given.isEmpty()) places = {given};
    for (const QString &place : std::as_const(places)) {
        const QFileInfo file(place);
        if (file.isFile() && file.isExecutable()) return file.canonicalFilePath();
    }
    return {};
}

bool AiHelper::hasSingingWorker() const
{
#ifdef Q_OS_LINUX
    if (!m_program.isEmpty() && qEnvironmentVariableIsEmpty("SWIFTIFY_AI_HELPER")) {
        const QFileInfo helper(m_program);
        const QFileInfo dir(helper.canonicalPath());
        const QFileInfo worker(QDir(helper.canonicalPath()).filePath(QStringLiteral("swiftify-tifa")));
        const auto writable = QFile::WriteGroup | QFile::WriteOther;
        if (!worker.isFile() || !worker.isExecutable() || worker.isSymLink()
            || helper.ownerId() != worker.ownerId() || helper.ownerId() != dir.ownerId()
            || (worker.permissions() & writable) || (dir.permissions() & writable)) return false;
        // Match swiftify-ai's sibling check before *any* child starts.
        // QFileDevice::Permissions does not expose setuid/setgid bits.
        const auto path = worker.absoluteFilePath();
        struct stat file {};
        if (::lstat(QFile::encodeName(path).constData(), &file) != 0 || !S_ISREG(file.st_mode)
            || !(file.st_mode & S_IXUSR) || (file.st_mode & (S_ISUID | S_ISGID | S_IWGRP | S_IWOTH))
            || file.st_uid != helper.ownerId()) return false;
        // Verify the installed ABI before offering a large download. No
        // weights, GPU enumeration, user arguments or inherited environment.
        QProcess probe;
        QProcessEnvironment environment;
        environment.insert(QStringLiteral("LANG"), QStringLiteral("C"));
        environment.insert(QStringLiteral("ORT_DISABLE_TELEMETRY"), QStringLiteral("1"));
        probe.setProcessEnvironment(environment);
        probe.setWorkingDirectory(QStringLiteral("/"));
        probe.setStandardInputFile(QProcess::nullDevice());
        probe.start(path, {QStringLiteral("--capabilities")});
        if (!probe.waitForFinished(750)) {
            probe.kill();
            return false;
        }
        return probe.exitStatus() == QProcess::NormalExit && probe.exitCode() == 0
            && probe.readAllStandardOutput() == "swiftify-tifa/1 cpu\n";
    }
#endif
    return false;
}

void AiHelper::releaseIdleSpeech()
{
    // ID zero is reserved: its acknowledgement cannot finish a real job.
    if (!m_job && !m_stopping && isRunning())
        m_process.write("{\"id\":0,\"job\":\"release\"}\n");
}

QCoro::Task<QJsonObject> AiHelper::run(QJsonObject request, QByteArray payload, CancelToken token,
                                       std::function<void(const QJsonObject &)> said)
{
    throwIfCancelled(token);
    if (!isAvailable()) throw AiError(QStringLiteral("helper"));
    const auto job = std::make_shared<AiJob>();
    job->id = ++m_lastId;
    request.insert(QStringLiteral("id"), qint64(job->id));
    job->header = QJsonDocument(request).toJson(QJsonDocument::Compact) + '\n';
    job->payload = std::move(payload);
    job->said = std::move(said);
    const auto withdrawn = std::make_shared<std::function<void()>>([helper = QPointer(this), id = job->id] {
        if (helper) helper->withdraw(id);
    });
    if (token) token->watch(withdrawn);
    m_waiting.push_back(job);
    // after this has begun to wait
    QMetaObject::invokeMethod(this, &AiHelper::next, Qt::QueuedConnection);
    const auto [ok, result] = co_await qCoro(job.get(), &AiJob::finished);
    if (job->abandoned) throw Cancelled();
    throwIfCancelled(token);
    if (!ok) throw AiError(result.value(QLatin1StringView("error")).toString(QStringLiteral("helper")));
    co_return result;
}

void AiHelper::next()
{
    if (m_stopping || m_job || m_waiting.empty()) return;
    m_idle.stop();
    if (m_process.state() == QProcess::NotRunning) {
        m_read.clear();
        m_process.start(m_program, QStringList());
    }
    m_job = m_waiting.front();
    m_waiting.pop_front();
    m_process.write(std::exchange(m_job->header, {}));
    if (auto payload = std::exchange(m_job->payload, {}); !payload.isEmpty()) m_process.write(payload);
}

void AiHelper::read()
{
    m_read += m_process.readAllStandardOutput();
    qsizetype start = 0;
    for (qsizetype end = m_read.indexOf('\n', start); end >= 0; end = m_read.indexOf('\n', start)) {
        const auto message = QJsonDocument::fromJson(QByteArrayView(m_read).sliced(start, end - start).toByteArray()).object();
        start = end + 1;
        if (!m_job || quint64(message.value(QLatin1StringView("id")).toDouble()) != m_job->id) continue;
        if (message.contains(QLatin1StringView("error"))) {
            finish(false, message);
        } else if (const auto result = message.value(QLatin1StringView("result")); result.isObject()) {
            finish(true, result.toObject());
        } else if (m_job->said) {
            m_job->said(message);
        }
    }
    m_read.remove(0, start);
    if (m_read.size() > kMostRead) m_process.kill();
}

void AiHelper::retireIdle()
{
    if (m_job || !isRunning()) return;
    if (m_stopping) {
        // Do not leave queued work waiting indefinitely for model teardown.
        m_process.kill();
        return;
    }
    if (!m_waiting.empty()) return;
    // EOF is irreversible. The old process can still be running while it
    // releases its models. Keep new requests queued until ended() restarts it.
    m_stopping = true;
    m_process.closeWriteChannel();
    m_idle.start(2'000);
}

void AiHelper::ended()
{
    m_idle.stop();
    if (std::exchange(m_stopping, false)) {
        m_read.clear();
        QMetaObject::invokeMethod(this, &AiHelper::next, Qt::QueuedConnection);
        return;
    }
    if (m_job) finish(false, {{QStringLiteral("error"), QStringLiteral("helper")}});
}

void AiHelper::finish(bool ok, const QJsonObject &result)
{
    const auto job = std::exchange(m_job, {});
    m_idle.start(kIdleMs);
    if (!m_waiting.empty()) QMetaObject::invokeMethod(this, &AiHelper::next, Qt::QueuedConnection);
    emit job->finished(ok, result);
}

void AiHelper::withdraw(quint64 id)
{
    if (m_job && m_job->id == id) {
        // Ignore trailing replies and let ended() start the next job. Waiting
        // here used to block the UI for up to a second on each queue change.
        const auto stopped = std::exchange(m_job, {});
        m_stopping = m_process.state() != QProcess::NotRunning;
        if (m_stopping) m_process.kill();
        else QMetaObject::invokeMethod(this, &AiHelper::next, Qt::QueuedConnection);
        emit stopped->finished(false, {});
        return;
    }
    const auto job = std::find_if(m_waiting.begin(), m_waiting.end(), [id](const auto &each) { return each->id == id; });
    if (job == m_waiting.end()) return;
    const auto gone = *job;
    m_waiting.erase(job);
    emit gone->finished(false, {});
}

} // namespace swiftify
