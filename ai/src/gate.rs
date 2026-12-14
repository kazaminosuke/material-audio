// SPDX-License-Identifier: GPL-3.0-or-later

//! Whether lyrics that already have times are put right, and where.
//!
//! The lyrics' own times are a guess like any other: they may be off as a
//! whole, drift, or be wrong line by line. So they are not taken as the truth
//! that what was heard must agree with. Each line is moved by what was heard
//! of it, when that was clear, and kept where it was when it was not. Three
//! ways are tried in turn:
//!
//! - global: most lines agree on one offset from their times;
//! - local: lines agree with their neighbours, as when the lyrics drift;
//! - resync: the times have nothing to do with the song, but the song was
//!   heard so clearly from end to end that the times can be laid anew.
//!
//! What protects against a wrong correction is what was heard, line by line:
//! a line that moves far must be heard clearly, few may, and the result must
//! keep its order. The thresholds come from a simulation fitted to the
//! measured errors in docs/history (experiments/session-2026-12-14/gate).

/// how far apart lines may be and still agree on an offset
pub(crate) const TOGETHER_MS: f32 = 150.0;
/// the least agreement on one offset for the global way
pub(crate) const GLOBAL: f32 = 0.6;
/// below this, the times may have nothing to do with the song
pub(crate) const UNRELATED: f32 = 0.3;

/// a line heard this clearly may be believed wherever it was heard
pub(crate) const CLEAR: f32 = 0.85;
/// one heard less clearly than this must be found closer to its time
pub(crate) const FAINT: f32 = 0.4;
pub(crate) const NEARBY_MS: f32 = 500.0;
pub(crate) const FAINT_MS: f32 = 200.0;
/// a line found closer than this to where it is expected stays there: the
/// difference is within what the model gets wrong
const STILL_MS: f32 = 250.0;
/// a move further than this is a far one, and only so many may be made
const FAR_MS: f32 = 1500.0;
const FAR_SHARE: f32 = 0.25;
/// at least this share of the lines must have been made out
const HEARD_SHARE: f32 = 0.75;
/// a line out of order may take what was heard of it if it was this clear
const ORDERLY: f32 = 0.5;

/// lines this close together were pressed together by the model
const PILED_MS: f32 = 300.0;
const PILED_SHARE: f32 = 0.05;
/// lines on each side that a line's own offset is taken from
const NEIGHBOURS: usize = 3;
const LOCAL_AGREED: f32 = 0.5;
const LOCAL_SHARE: f32 = 0.8;
/// neighbouring offsets further apart than this are a step, not a drift
const STEP_MS: f32 = 1000.0;
/// a line takes a neighbour's offset when its own difference is this close
const NEIGHBOUR_MS: f32 = 500.0;

/// to lay the times anew, what was heard must be this clear
const RESYNC_SURE: f32 = 0.75;
const RESYNC_SHARE: f32 = 0.9;

/// The way the times were put right.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Path {
    Global,
    Local,
    Resync,
}

/// Why times could not be put right.
pub type Refusal = &'static str;

/// Where each line starts, and how sure of it.
#[derive(Clone, Debug, PartialEq)]
pub struct Placed {
    pub starts: Vec<f32>,
    /// moved to where it was heard, or, within STILL_MS, made out there
    pub heard: Vec<bool>,
    /// moved to where it was heard
    pub moved: Vec<bool>,
}

impl Placed {
    /// how much later than `known` the lines were placed, in the middle
    pub(crate) fn offset(&self, known: &[u32]) -> f32 {
        median(
            self.starts
                .iter()
                .zip(known)
                .map(|(at, &known)| at - known as f32)
                .collect(),
        )
    }
}

/// how far most of `apart` (difference, weight) is, and how much of the weight
/// says so
pub(crate) fn agreement(apart: &[(f32, f32)]) -> (f32, f32) {
    let near = |at: f32, (apart, sure): (f32, f32)| {
        sure * (-((apart - at) / TOGETHER_MS).powi(2) / 2.0).exp()
    };
    let agree = |at: f32| apart.iter().map(|&each| near(at, each)).sum::<f32>();
    let Some(best) = apart
        .iter()
        .map(|each| each.0)
        .max_by(|&a, &b| agree(a).total_cmp(&agree(b)))
    else {
        return (0.0, 0.0);
    };
    let all = agree(best);
    let middle = apart
        .iter()
        .map(|&each| near(best, each) * each.0)
        .sum::<f32>()
        / all;
    (middle, all / apart.iter().map(|each| each.1).sum::<f32>())
}

/// whether a line heard at `heard` with `sure` can be believed against `expected`
pub(crate) fn believed(heard: Option<f32>, sure: f32, expected: f32) -> bool {
    heard.is_some_and(|heard| {
        let nearby = if sure < FAINT { FAINT_MS } else { NEARBY_MS };
        (heard - expected).abs() < nearby || sure >= CLEAR
    })
}

/// Lines where they are `expected`, each moved to where it was `heard` when
/// that can be believed. `length` is the song's, in milliseconds.
pub(crate) fn place(
    heard: &[Option<f32>],
    sure: &[f32],
    expected: &[f32],
    length: f32,
) -> Result<Placed, Refusal> {
    let count = expected.len();
    let mut ok: Vec<bool> = (0..count)
        .map(|line| believed(heard[line], sure[line], expected[line]))
        .collect();
    let mut moved = vec![false; count];
    let mut starts: Vec<f32> = expected.iter().map(|at| at.max(0.0)).collect();
    for line in 0..count {
        if let (true, Some(at)) = (ok[line], heard[line])
            && (at - expected[line]).abs() >= STILL_MS
        {
            starts[line] = at;
            moved[line] = true;
        }
    }
    let mut far: Vec<bool> = (0..count)
        .map(|line| moved[line] && (starts[line] - expected[line]).abs() > FAR_MS)
        .collect();
    if far.iter().filter(|&&far| far).count() as f32 > FAR_SHARE * count as f32 {
        return Err("far");
    }
    // Lines out of order: a far move is undone, and a line left where the
    // lyrics had it takes what was heard of it if that fits between the two
    // beside it, since then it is the lyrics' time that is out of order. A
    // line put in order so is not undone as a far move, or the two would
    // take turns.
    for _ in 0..count {
        let mut changed = false;
        for line in 1..count {
            if starts[line] > starts[line - 1] {
                continue;
            }
            for each in [line - 1, line] {
                if far[each] {
                    starts[each] = expected[each].max(0.0);
                    far[each] = false;
                    moved[each] = false;
                    ok[each] = false;
                    changed = true;
                } else if let (false, Some(at)) = (moved[each], heard[each]) {
                    let after = each
                        .checked_sub(1)
                        .map_or(f32::MIN, |before| starts[before]);
                    let before = starts.get(each + 1).copied().unwrap_or(f32::MAX);
                    if sure[each] >= ORDERLY && after < at && at < before && at != starts[each] {
                        starts[each] = at;
                        moved[each] = true;
                        ok[each] = true;
                        changed = true;
                    }
                }
            }
        }
        if !changed {
            break;
        }
    }
    if starts.windows(2).any(|pair| pair[0] >= pair[1])
        || starts.iter().any(|&at| at < 0.0 || at >= length)
    {
        return Err("order");
    }
    if (ok.iter().filter(|&&ok| ok).count() as f32) < HEARD_SHARE * count as f32 {
        return Err("unheard");
    }
    Ok(Placed {
        starts,
        heard: ok,
        moved,
    })
}

/// whether the model pressed many lines together, as it does when it cannot
/// find them
fn piled(heard: &[Option<f32>]) -> bool {
    let starts: Vec<f32> = heard.iter().flatten().copied().collect();
    let gaps = starts.len().saturating_sub(1);
    let close = starts
        .windows(2)
        .filter(|pair| pair[1] - pair[0] < PILED_MS)
        .count();
    gaps > 0 && close as f32 > PILED_SHARE * gaps as f32
}

/// When each line is expected, by the offset of the lines around it; for
/// lyrics whose times drift from the song.
pub(crate) fn local(
    heard: &[Option<f32>],
    sure: &[f32],
    known: &[u32],
) -> Result<Vec<f32>, Refusal> {
    if piled(heard) {
        return Err("piled");
    }
    let count = known.len();
    let window = |line: usize| line.saturating_sub(NEIGHBOURS)..(line + NEIGHBOURS + 1).min(count);
    let offsets: Vec<(f32, f32)> = (0..count)
        .map(|line| {
            let apart: Vec<(f32, f32)> = window(line)
                .filter_map(|each| Some((heard[each]? - known[each] as f32, sure[each] + 1e-6)))
                .collect();
            agreement(&apart)
        })
        .collect();
    let agreed = offsets.iter().filter(|each| each.1 >= LOCAL_AGREED).count();
    if (agreed as f32) < LOCAL_SHARE * count as f32 {
        return Err("disagreed");
    }
    if offsets
        .windows(2)
        .any(|pair| (pair[1].0 - pair[0].0).abs() > STEP_MS)
    {
        return Err("step");
    }
    Ok((0..count)
        .map(|line| {
            let own = offsets[line].0;
            let by = heard[line].map_or(own, |at| {
                let apart = at - known[line] as f32;
                window(line)
                    .map(|each| offsets[each].0)
                    .min_by(|a, b| (a - apart).abs().total_cmp(&(b - apart).abs()))
                    .filter(|nearest| (nearest - apart).abs() < NEIGHBOUR_MS)
                    .unwrap_or(own)
            });
            known[line] as f32 + by
        })
        .collect())
}

/// whether what was heard can stand alone, without the lyrics' times
pub(crate) fn resync(heard: &[Option<f32>], sure: &[f32], length: f32) -> Result<Placed, Refusal> {
    let count = heard.len();
    let Some(starts) = heard.iter().copied().collect::<Option<Vec<f32>>>() else {
        return Err("unheard");
    };
    let mean = sure.iter().sum::<f32>() / count.max(1) as f32;
    let clear = sure.iter().filter(|&&sure| sure >= ORDERLY).count();
    if count == 0
        || mean < RESYNC_SURE
        || (clear as f32) < RESYNC_SHARE * count as f32
        || piled(heard)
        || starts.windows(2).any(|pair| pair[0] >= pair[1])
        || starts.iter().any(|&at| at < 0.0 || at >= length)
    {
        return Err("unclear");
    }
    Ok(Placed {
        starts,
        heard: vec![true; count],
        moved: vec![true; count],
    })
}

/// the middle of `values`
fn median(mut values: Vec<f32>) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    values.sort_by(f32::total_cmp);
    let middle = values.len() / 2;
    if values.len() % 2 == 1 {
        values[middle]
    } else {
        (values[middle - 1] + values[middle]) / 2.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn heard(at: &[f32]) -> Vec<Option<f32>> {
        at.iter().map(|&at| Some(at)).collect()
    }

    #[test]
    fn a_line_close_to_its_time_stays_and_a_clear_far_one_moves() {
        let expected = [1_000.0, 5_000.0, 9_000.0, 13_000.0, 17_000.0];
        let found = heard(&[1_100.0, 5_400.0, 11_500.0, 13_050.0, 16_990.0]);
        let sure = [0.9, 0.7, 0.95, 0.9, 0.9];
        let placed = place(&found, &sure, &expected, 60_000.0).unwrap();
        // within the model's own error: kept, but made out
        assert_eq!(placed.starts[0], 1_000.0);
        assert!(placed.heard[0] && !placed.moved[0]);
        // 400 ms off, heard well enough to believe: moved
        assert_eq!(placed.starts[1], 5_400.0);
        // 2.5 s off, but heard clearly, and the only far one
        assert_eq!(placed.starts[2], 11_500.0);
        assert!(placed.moved[2]);
    }

    #[test]
    fn far_moves_are_few_and_heard_clearly() {
        let expected: Vec<f32> = (0..8).map(|line| line as f32 * 4_000.0 + 1_000.0).collect();
        let mut found: Vec<Option<f32>> = expected.iter().map(|&at| Some(at)).collect();
        let mut sure = vec![0.9; 8];
        // a faint line heard 2 s away is not believed
        found[3] = Some(expected[3] + 2_000.0);
        sure[3] = 0.6;
        let placed = place(&found, &sure, &expected, 60_000.0).unwrap();
        assert_eq!(placed.starts[3], expected[3]);
        assert!(!placed.heard[3]);
        // more than a quarter moving far is more likely a wrong song
        for line in 0..3 {
            found[line] = Some(expected[line] + 2_000.0);
        }
        sure[3] = 0.9;
        assert_eq!(place(&found, &sure, &expected, 60_000.0), Err("far"));
    }

    #[test]
    fn a_line_out_of_order_in_the_lyrics_takes_where_it_was_heard() {
        let expected = [1_000.0, 9_000.0, 5_000.0, 13_000.0];
        // the second line's time is wrong in the lyrics, and it was heard
        // only faintly, so it is not believed far away, but it fits in order
        let found = heard(&[1_000.0, 3_000.0, 5_000.0, 13_000.0]);
        let sure = [0.9, 0.55, 0.9, 0.9];
        let placed = place(&found, &sure, &expected, 60_000.0).unwrap();
        assert_eq!(placed.starts, [1_000.0, 3_000.0, 5_000.0, 13_000.0]);
    }

    #[test]
    fn two_lines_swapped_in_the_lyrics_both_take_where_they_were_heard() {
        let expected = [1_000.0, 5_000.0, 11_000.0, 7_000.0, 15_000.0];
        // the third, heard faintly 2 s early, is put in order first; the
        // fourth, heard clearly 4 s late, is undone and then put in order too,
        // without the third being undone in turn
        let found = heard(&[1_000.0, 5_000.0, 9_000.0, 10_950.0, 15_000.0]);
        let sure = [0.9, 0.9, 0.8, 0.93, 0.9];
        let placed = place(&found, &sure, &expected, 60_000.0).unwrap();
        assert_eq!(
            placed.starts,
            [1_000.0, 5_000.0, 9_000.0, 10_950.0, 15_000.0]
        );
    }

    #[test]
    fn drifting_times_are_followed_line_by_line() {
        // lyrics that fall 1.5% further behind the song with each second
        let song: Vec<f32> = (0..30)
            .map(|line| 2_000.0 + line as f32 * 6_000.0)
            .collect();
        let known: Vec<u32> = song.iter().map(|&at| (at / 1.015) as u32).collect();
        let found = heard(&song);
        let sure = vec![0.9; 30];
        let expected = local(&found, &sure, &known).unwrap();
        let placed = place(&found, &sure, &expected, 200_000.0).unwrap();
        for (at, truth) in placed.starts.iter().zip(&song) {
            assert!((at - truth).abs() < STILL_MS, "{at} {truth}");
        }
        // a whole-song offset cannot say the same of them
        let apart: Vec<(f32, f32)> = song
            .iter()
            .zip(&known)
            .map(|(at, &k)| (at - k as f32, 0.9))
            .collect();
        assert!(agreement(&apart).1 < GLOBAL);
    }

    #[test]
    fn a_step_or_piled_lines_are_not_followed() {
        let song: Vec<f32> = (0..20)
            .map(|line| 2_000.0 + line as f32 * 5_000.0)
            .collect();
        let mut known: Vec<u32> = song.iter().map(|&at| at as u32).collect();
        for at in &mut known[10..] {
            *at -= 8_000;
        }
        assert_eq!(local(&heard(&song), &[0.9; 20], &known), Err("step"));
        let mut piled_up = song.clone();
        for line in 5..12 {
            piled_up[line] = piled_up[4] + 100.0 * (line - 4) as f32;
        }
        assert_eq!(local(&heard(&piled_up), &[0.9; 20], &known), Err("piled"));
    }

    #[test]
    fn times_laid_anew_only_from_a_clear_hearing() {
        let song: Vec<f32> = (0..10)
            .map(|line| 2_000.0 + line as f32 * 4_000.0)
            .collect();
        assert!(resync(&heard(&song), &[0.9; 10], 60_000.0).is_ok());
        assert_eq!(resync(&heard(&song), &[0.6; 10], 60_000.0), Err("unclear"));
        let mut missing = heard(&song);
        missing[4] = None;
        assert_eq!(resync(&missing, &[0.9; 10], 60_000.0), Err("unheard"));
        let mut backwards = song.clone();
        backwards.swap(2, 3);
        assert_eq!(
            resync(&heard(&backwards), &[0.9; 10], 60_000.0),
            Err("unclear")
        );
    }

    /// Runs the gate on cases from experiments/session-2026-12-14/gate, to set
    /// its decisions beside the simulation's. As there, the global way places
    /// the free starts, without the anchored re-alignment. `GATE_CASES` is a
    /// JSON list of `{"free": [ms or null], "sure": [..], "known": [ms],
    /// "length": ms}`; `GATE_OUT` gets, for each, `{"path", "by", "starts"}`
    /// or `{"refused"}`. Run with
    /// `GATE_CASES=cases.json GATE_OUT=out.json cargo test -- --ignored gate_cases`.
    #[test]
    #[ignore]
    fn gate_cases() {
        #[derive(serde::Deserialize)]
        struct Case {
            free: Vec<Option<f32>>,
            sure: Vec<f32>,
            known: Vec<u32>,
            length: f32,
        }
        let decide = |case: &Case| -> Result<(Path, f32, Placed), Refusal> {
            let (heard, sure, known, length) = (&case.free, &case.sure, &case.known, case.length);
            // the app's own first check
            if sure.iter().sum::<f32>() / (sure.len() as f32) < 0.5 {
                return Err("weak");
            }
            let apart: Vec<(f32, f32)> = (0..known.len())
                .filter_map(|line| Some((heard[line]? - known[line] as f32, sure[line] + 1e-6)))
                .collect();
            let (by, agreed) = agreement(&apart);
            let mut refused = None;
            if agreed >= GLOBAL {
                let expected: Vec<f32> = known.iter().map(|&at| at as f32 + by).collect();
                match place(heard, sure, &expected, length) {
                    Ok(placed) => return Ok((Path::Global, by, placed)),
                    Err(why) => refused = Some(why),
                }
            }
            match local(heard, sure, known)
                .and_then(|expected| place(heard, sure, &expected, length))
            {
                Ok(placed) => return Ok((Path::Local, placed.offset(known), placed)),
                Err(why) => refused = refused.or(Some(why)),
            }
            if agreed < UNRELATED {
                match resync(heard, sure, length) {
                    Ok(placed) => return Ok((Path::Resync, placed.offset(known), placed)),
                    Err(why) => refused = refused.or(Some(why)),
                }
            }
            Err(refused.unwrap_or("mismatch"))
        };
        let path = |name| std::env::var(name).expect(name);
        let cases: Vec<Case> =
            serde_json::from_slice(&std::fs::read(path("GATE_CASES")).unwrap()).unwrap();
        let out: Vec<serde_json::Value> = cases
            .iter()
            .map(|case| match decide(case) {
                Ok((how, by, placed)) => {
                    serde_json::json!({"path": how, "by": by, "starts": placed.starts})
                }
                Err(why) => serde_json::json!({"refused": why}),
            })
            .collect();
        std::fs::write(path("GATE_OUT"), serde_json::to_vec(&out).unwrap()).unwrap();
    }
}
