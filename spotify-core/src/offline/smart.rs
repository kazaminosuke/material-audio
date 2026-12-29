// SPDX-License-Identifier: GPL-3.0-or-later

//! Which songs are kept without being asked for: those heard again and again,
//! the best liked and latest first, as far as the room given to them goes.

use std::collections::HashMap;

use serde::Deserialize;

use super::store::Track;

pub(crate) const DEFAULT_LIMIT: u64 = 1_000_000_000;
const DAY_MS: f64 = 86_400_000.0;
/// a song not heard for this long is worth half as much
const HALF_LIFE_DAYS: f64 = 30.0;

/// The audio formats a song may be kept in, the wanted one first. It is
/// stored as the service sends it, so this is all there is to choose.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Preset {
    #[default]
    OpusBest,
    OpusBalanced,
    Aac,
    Small,
}

impl Preset {
    pub(crate) fn from_code(code: u64) -> Self {
        match code {
            1 => Self::OpusBalanced,
            2 => Self::Aac,
            3 => Self::Small,
            _ => Self::OpusBest,
        }
    }

    pub(crate) fn ladder(self) -> &'static [u64] {
        match self {
            Self::OpusBest => &[774, 251, 141, 140],
            Self::OpusBalanced => &[251, 140, 250],
            Self::Aac => &[141, 140, 774, 251],
            Self::Small => &[250, 249, 140],
        }
    }

    /// about what a second takes, in bits: what is offered without Premium
    fn bitrate(self) -> u64 {
        match self {
            Self::Small => 70_000,
            _ => 135_000,
        }
    }

    pub(crate) fn estimate(self, duration_ms: u64) -> u64 {
        let duration = if duration_ms == 0 { 240_000 } else { duration_ms };
        duration.saturating_mul(self.bitrate()) / 8_000
    }
}

/// A song of the play history, or one that was liked.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Candidate {
    #[serde(flatten)]
    pub(crate) track: Track,
    pub(crate) plays: u32,
    /// of those, in the last two weeks
    pub(crate) recent_plays: u32,
    /// in ms since 1970; 0 when it never played
    pub(crate) last_played_at: u64,
    pub(crate) liked: bool,
}

impl Candidate {
    /// Played once is trying it out. Twice counts when both were lately, and
    /// a liked song needs no plays where those are wanted.
    pub(crate) fn is_wanted(&self, liked_too: bool) -> bool {
        if self.track.podcast {
            return false;
        }
        self.plays >= 3 || (self.plays >= 2 && self.recent_plays >= 2) || (liked_too && self.liked)
    }

    pub(crate) fn score(&self, now: u64) -> f64 {
        let days = now.saturating_sub(self.last_played_at) as f64 / DAY_MS;
        let heard = 2.0 * f64::from(self.recent_plays) + (1.0 + f64::from(self.plays)).ln();
        let heard = if self.last_played_at == 0 { 0.0 } else { heard * (-days / HALF_LIFE_DAYS).exp2() };
        heard + if self.liked { 0.5 } else { 0.0 }
    }
}

/// What a song already kept by itself takes, and is worth.
#[derive(Clone, Debug)]
pub(crate) struct Held {
    pub(crate) id: String,
    pub(crate) bytes: u64,
    pub(crate) score: f64,
}

/// Which of the `held` have to go, the least worth first, for `bytes` more of
/// a song worth `score` to fit into `limit`. None when it does not fit without
/// giving up something worth as much.
pub(crate) fn make_room(held: &[Held], limit: u64, bytes: u64, score: f64) -> Option<Vec<String>> {
    let mut taken: u64 = held.iter().map(|song| song.bytes).sum();
    let mut order: Vec<&Held> = held.iter().filter(|song| song.score < score).collect();
    order.sort_by(|a, b| a.score.total_cmp(&b.score));
    let mut gone = Vec::new();
    for song in order {
        if taken.saturating_add(bytes) <= limit {
            break;
        }
        taken -= song.bytes;
        gone.push(song.id.clone());
    }
    (taken.saturating_add(bytes) <= limit).then_some(gone)
}

/// The candidates worth fetching now, the best first: those that fit into
/// `limit` along with what is held and worth more.
pub(crate) fn plan<'a>(
    candidates: &'a HashMap<String, Candidate>,
    held: &[Held],
    limit: u64,
    now: u64,
    size: impl Fn(&Candidate) -> u64,
    wanted: impl Fn(&Candidate) -> bool,
) -> Vec<&'a Candidate> {
    enum Item<'a, 'b> {
        Held(&'b Held),
        New(&'a Candidate),
    }
    let mut items: Vec<(f64, Item)> = held.iter().map(|song| (song.score, Item::Held(song))).collect();
    items.extend(
        candidates.values().filter(|candidate| wanted(candidate)).map(|candidate| (candidate.score(now), Item::New(candidate))),
    );
    // what is there stays ahead of a new one worth the same
    items.sort_by(|(a, one), (b, other)| {
        b.total_cmp(a).then_with(|| match (one, other) {
            (Item::Held(_), Item::New(_)) => std::cmp::Ordering::Less,
            (Item::New(_), Item::Held(_)) => std::cmp::Ordering::Greater,
            (Item::New(one), Item::New(other)) => one.track.id.cmp(&other.track.id),
            (Item::Held(one), Item::Held(other)) => one.id.cmp(&other.id),
        })
    });
    let mut left = limit;
    let mut chosen = Vec::new();
    for (_, item) in items {
        let bytes = match &item {
            Item::Held(song) => song.bytes,
            Item::New(candidate) => size(candidate),
        };
        // a long recording that does not fit leaves room for shorter ones
        let Some(rest) = left.checked_sub(bytes) else { continue };
        left = rest;
        if let Item::New(candidate) = item {
            chosen.push(candidate);
        }
    }
    chosen
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::offline::store::tests::track;

    const NOW: u64 = 1_800_000_000_000;

    pub(crate) fn heard(id: &str, plays: u32, recent: u32, days_ago: u64) -> Candidate {
        Candidate {
            track: track(id),
            plays,
            recent_plays: recent,
            last_played_at: NOW - days_ago * DAY_MS as u64,
            liked: false,
        }
    }

    #[test]
    fn presets_go_down_their_own_ladders() {
        let ladders = [0, 1, 2, 3].map(|code| Preset::from_code(code).ladder());
        assert_eq!(ladders[0], [774, 251, 141, 140]);
        assert_eq!(ladders[1], [251, 140, 250]);
        assert_eq!(ladders[2], [141, 140, 774, 251]);
        assert_eq!(ladders[3], [250, 249, 140]);
        assert_eq!(Preset::from_code(9), Preset::OpusBest);
        assert!(Preset::Small.estimate(200_000) < Preset::OpusBest.estimate(200_000));
    }

    #[test]
    fn a_song_tried_once_is_not_wanted_and_liked_ones_only_when_asked_for() {
        assert!(!heard("a", 1, 1, 0).is_wanted(true));
        assert!(!heard("a", 2, 1, 0).is_wanted(false));
        assert!(heard("a", 2, 2, 0).is_wanted(false));
        assert!(heard("a", 3, 0, 60).is_wanted(false));
        let liked = Candidate { liked: true, ..Candidate::default() };
        assert!(liked.is_wanted(true));
        assert!(!liked.is_wanted(false));
        let mut episode = heard("a", 9, 9, 0);
        episode.track.podcast = true;
        assert!(!episode.is_wanted(true));
    }

    #[test]
    fn what_is_heard_more_and_later_is_worth_more() {
        let score = |candidate: Candidate| candidate.score(NOW);
        assert!(score(heard("a", 5, 5, 0)) > score(heard("a", 5, 2, 0)));
        assert!(score(heard("a", 9, 0, 20)) > score(heard("a", 3, 0, 20)));
        assert!(score(heard("a", 5, 0, 20)) > score(heard("a", 5, 0, 90)));
        // lately on repeat beats an old favourite
        assert!(score(heard("a", 4, 4, 1)) > score(heard("a", 200, 0, 60)));
        // and any song heard beats one that was only liked
        let liked = Candidate { liked: true, ..Candidate::default() };
        assert!(score(heard("a", 2, 2, 5)) > liked.score(NOW));
        assert!(liked.score(NOW) > 0.0);
    }

    fn held(id: &str, bytes: u64, score: f64) -> Held {
        Held { id: id.into(), bytes, score }
    }

    #[test]
    fn room_is_made_from_the_least_worth_up_and_never_from_better_songs() {
        let songs = [held("best", 40, 9.0), held("worst", 30, 1.0), held("middle", 30, 4.0)];
        assert_eq!(make_room(&songs, 200, 40, 5.0), Some(vec![]));
        assert_eq!(make_room(&songs, 110, 40, 5.0), Some(vec!["worst".into()]));
        assert_eq!(make_room(&songs, 100, 60, 5.0), Some(vec!["worst".into(), "middle".into()]));
        assert_eq!(make_room(&songs, 100, 61, 5.0), None);
        assert_eq!(make_room(&songs, 100, 10, 1.0), None);
        // a smaller limit is met with nothing to add
        assert_eq!(make_room(&songs, 45, 0, f64::INFINITY), Some(vec!["worst".into(), "middle".into()]));
    }

    #[test]
    fn the_plan_fills_the_limit_from_the_top() {
        let candidates: HashMap<_, _> = [heard("a", 9, 9, 0), heard("b", 6, 6, 0), heard("c", 3, 3, 0), heard("d", 1, 1, 0)]
            .into_iter().map(|candidate| (candidate.track.id.clone(), candidate)).collect();
        let ids = |limit, held: &[Held]| -> Vec<String> {
            plan(&candidates, held, limit, NOW, |_| 100, |candidate| candidate.is_wanted(false)).iter()
                .map(|candidate| candidate.track.id.clone()).collect()
        };
        assert_eq!(ids(1_000, &[]), ["a", "b", "c"]);
        assert_eq!(ids(250, &[]), ["a", "b"]);
        // what is there and worth more takes its room first
        assert_eq!(ids(250, &[held("x", 100, 100.0)]), ["a"]);
        assert_eq!(ids(250, &[held("x", 100, 0.1)]), ["a", "b"]);
        assert!(ids(99, &[]).is_empty());
    }

    #[test]
    fn the_first_limit_is_a_gigabyte() {
        assert_eq!(DEFAULT_LIMIT, 1_000_000_000);
    }
}
