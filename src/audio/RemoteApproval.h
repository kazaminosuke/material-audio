// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QDeadlineTimer>
#include <QObject>
#include <QTimer>

#include <array>
#include <functional>

namespace swiftify {

/// What the paired iPad asks of this computer waits here until the person at
/// it answers. The one who asks has already proved it holds the pairing code;
/// this decides whether it gets anything.
///
/// One request waits at a time. A refusal, or no answer, also refuses what
/// follows for a while, so nobody is asked over and over. The sign-in is
/// asked about every single time.
class RemoteApproval : public QObject {
    Q_OBJECT

public:
    enum Kind { None = 0, SignIn = 1, LyricTiming = 2 };
    enum class Answer { Waiting, Allowed, Refused };

    struct Waits {
        /// how long a request waits for an answer before it is refused
        int answerMs = 90'000;
        /// how long a refusal lasts
        int signInMs = 30'000;
        int timingMs = 600'000;
        /// requests taken back unanswered this close together count as a refusal
        int withdrawnMs = 60'000;
    };
    static constexpr int kMostWithdrawn = 3;

    explicit RemoteApproval(QObject *parent = nullptr);
    RemoteApproval(Waits waits, QObject *parent = nullptr);

    /// `decided` is called later, once, only when this returns Waiting and the
    /// request is not withdrawn first.
    Answer ask(Kind kind, std::function<void(bool)> decided);
    Kind pending() const { return m_kind; }
    /// The person's answer to what is waiting.
    void decide(bool allow);
    /// Whoever asked is gone.
    void withdraw();
    /// Forgets what was refused, as when listening is turned on again.
    void reset();

    /// Lyric timing is allowed without asking. Never the sign-in.
    bool timingAllowed() const { return m_timingAllowed; }
    void setTimingAllowed(bool allowed) { m_timingAllowed = allowed; }

signals:
    /// something waits for an answer, or no longer does
    void changed();

private:
    std::function<void(bool)> finish();
    void refuseFor(Kind kind);

    Waits m_waits;
    Kind m_kind = None;
    std::function<void(bool)> m_decided;
    QTimer m_timeout;
    std::array<QDeadlineTimer, 3> m_refused;
    QDeadlineTimer m_withdrawnUntil;
    int m_withdrawn = 0;
    bool m_timingAllowed = false;
};

} // namespace swiftify
