// SPDX-License-Identifier: GPL-3.0-or-later

//! The likeliest times for lyrics that may each be sung in more ways than
//! one: a Viterbi search over a CTC trellis whose targets are a lattice, with
//! what the lyrics' own times say weighed in.

use crate::{
    scores::{FIRST, LETTERS, NOTHING, SPACE, Scores},
    speech::Voice,
};

/// the most that is kept to find the way back by, in bytes
const MOST_CELLS: usize = 1 << 30;

/// where a line is expected
#[derive(Clone, Copy, Debug)]
pub struct Anchor {
    /// the frame
    pub at: f32,
    /// frames it may be away for nothing
    pub slack: f32,
    /// what each frame more costs, as a logarithm
    pub cost: f32,
    /// what it costs at most
    pub most: f32,
}

impl Anchor {
    fn cost(&self, frame: usize) -> f32 {
        (((frame as f32 - self.at).abs() - self.slack).max(0.0) * self.cost).min(self.most)
    }
}

/// letters in the order they may be sung in
#[derive(Debug, Default)]
pub struct Lattice {
    letters: Vec<u16>,
    /// the letters that may come before each: a range of `from`
    before: Vec<(usize, usize)>,
    from: Vec<u32>,
    /// whether it may be the very first
    opens: Vec<bool>,
    /// the line that begins with it
    line: Vec<Option<usize>>,
    /// the last letters of what was added last
    ends: Vec<u32>,
}

impl Lattice {
    pub fn len(&self) -> usize {
        self.letters.len()
    }

    /// adds what is sung next, as any one of `ways`; where each way's letters
    /// are. `line` is the line that begins here, if one does
    pub fn add(&mut self, ways: &[Vec<u16>], line: Option<usize>) -> Vec<std::ops::Range<usize>> {
        let first = self.letters.is_empty();
        let before = std::mem::take(&mut self.ends);
        let mut places = Vec::with_capacity(ways.len());
        for way in ways.iter().filter(|way| !way.is_empty()) {
            let start = self.letters.len();
            for (index, &letter) in way.iter().enumerate() {
                let from = self.from.len();
                if index == 0 {
                    self.from.extend_from_slice(&before);
                } else {
                    self.from.push((self.letters.len() - 1) as u32);
                }
                self.before.push((from, self.from.len()));
                self.letters.push(letter);
                self.opens.push(first && index == 0);
                self.line.push(line.filter(|_| index == 0));
            }
            self.ends.push((self.letters.len() - 1) as u32);
            places.push(start..self.letters.len());
        }
        if places.is_empty() {
            self.ends = before;
        }
        places
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Unaligned {
    /// more sounds than there are frames to put them in, or none
    TooShort,
    /// more than can be held in memory
    TooLong,
}

/// the first frame of each letter, and the one after its last; none for those
/// of the ways not taken
pub type Spans = Vec<Option<(usize, usize)>>;

/// reusable buffers across multiple Viterbi passes on the same song
#[derive(Default)]
pub struct Workspace {
    sung: Vec<f32>,
    past: Vec<f32>,
    steps: Vec<u8>,
}

/// `anchors`, when given, has one for each line
#[allow(dead_code)]
pub fn align(
    scores: &Scores,
    lattice: &Lattice,
    anchors: Option<&[Anchor]>,
) -> Result<Spans, Unaligned> {
    align_with_workspace(scores, lattice, anchors, &mut Workspace::default())
}

/// `anchors`, when given, has one for each line; reuses `workspace` buffers
pub fn align_with_workspace(
    scores: &Scores,
    lattice: &Lattice,
    anchors: Option<&[Anchor]>,
    workspace: &mut Workspace,
) -> Result<Spans, Unaligned> {
    const STAY: u8 = 0;
    const OPEN: u8 = 1;
    const SUNG: u8 = 0x80;
    let (frames, count) = (scores.frames(), lattice.len());
    if count == 0 || frames == 0 {
        return Err(Unaligned::TooShort);
    }
    let Some(cells) = frames.checked_mul(count).filter(|&c| c <= MOST_CELLS) else {
        return Err(Unaligned::TooLong);
    };
    let none = f32::NEG_INFINITY;
    // the likeliest way to be at each letter, or past it, by now
    workspace.sung.clear();
    workspace.sung.resize(count, none);
    workspace.past.clear();
    workspace.past.resize(count, none);
    let sung = &mut workspace.sung[..count];
    let past = &mut workspace.past[..count];
    let mut before_all = 0.0;
    // how each was come by: for a letter, having stayed, or begun with it, or
    // which of those before it and whether straight from it; and, as the top
    // bit, whether what is past it was it just before
    if workspace.steps.len() < cells {
        workspace.steps.resize(cells, 0);
    }
    let all_steps = &mut workspace.steps[..cells];
    for t in 0..frames {
        let frame = scores.frame(t);
        // Phoneme models use a CTC blank; the music model also has space.
        let blank = frame[usize::from(NOTHING)];
        let quiet = match scores.speech {
            Some(_) => blank,
            None => blank.max(frame[usize::from(SPACE)]),
        };
        let steps = &mut all_steps[t * count..(t + 1) * count];
        // from the last, so that what comes before is still of the frame before
        for k in (0..count).rev() {
            let letter = lattice.letters[k];
            // this one's own, read once: the compiler cannot tell that those
            // read before it below are never it, and would read them again
            let (here_sung, here_past) = (sung[k], past[k]);
            let (mut best, mut step) = (none, STAY);
            let (first, end) = lattice.before[k];
            if end == first + 1 {
                let from = lattice.from[first] as usize;
                if past[from] > best {
                    (best, step) = (past[from], 3);
                }
                if sung[from] > best && lattice.letters[from] != letter {
                    (best, step) = (sung[from], 2);
                }
            } else {
                for (index, &from) in lattice.from[first..end].iter().enumerate() {
                    let from = from as usize;
                    let code = 2 + 2 * index as u8;
                    if past[from] > best {
                        (best, step) = (past[from], code + 1);
                    }
                    // straight after another, if they can be told apart
                    if sung[from] > best && lattice.letters[from] != letter {
                        (best, step) = (sung[from], code);
                    }
                }
            }
            if lattice.opens[k] && before_all > best {
                (best, step) = (before_all, OPEN);
            }
            if let (Some(line), Some(anchors)) = (lattice.line[k], anchors) {
                best -= anchors[line].cost(t);
            }
            if here_sung >= best {
                (best, step) = (here_sung, STAY);
            }
            let left = here_sung > here_past;
            past[k] = here_sung.max(here_past) + quiet;
            sung[k] = best + frame[usize::from(letter)];
            steps[k] = step | if left { SUNG } else { 0 };
        }
        before_all += quiet;
    }

    let (mut at, mut singing, mut best) = (0, true, none);
    for &end in &lattice.ends {
        let end = end as usize;
        for (value, sings) in [(sung[end], true), (past[end], false)] {
            if value > best {
                (at, singing, best) = (end, sings, value);
            }
        }
    }
    if best == none {
        return Err(Unaligned::TooShort);
    }
    let mut spans: Spans = vec![None; count];
    for t in (0..frames).rev() {
        let step = all_steps[t * count + at];
        if !singing {
            singing = step & SUNG != 0;
            continue;
        }
        let span = spans[at].get_or_insert((t, t + 1));
        span.0 = t;
        match step & !SUNG {
            STAY => {}
            OPEN => break,
            code => {
                at = lattice.from[lattice.before[at].0 + usize::from(code / 2 - 1)] as usize;
                singing = code % 2 == 0;
            }
        }
    }
    Ok(spans)
}

/// how sure it is of a letter where it was put, 0 to 1: how likely it is
/// beside the likeliest real letter/phoneme there, at its best
pub fn confidence(scores: &Scores, letter: u16, span: (usize, usize)) -> f32 {
    // Exclude silence, blank, space, and non-letter special tokens (UNKNOWN,
    // UNK/SOS/EOS, and HuBERT's trailing pau/sil) from competing as rivals.
    let range = match scores.speech {
        Some(Voice::Hubert) => 4..46,
        Some(Voice::Mms) => 4..31,
        None => usize::from(FIRST)..LETTERS,
    };
    (span.0..span.1)
        .map(|t| {
            let frame = scores.frame(t);
            let rival = frame[range.clone()]
                .iter()
                .copied()
                .fold(f32::NEG_INFINITY, f32::max);
            // A dead-silence/pure-blank frame (all real letters ~1e-5 below
            // blank) must not score high relative confidence, while preserving
            // dense-mix synthetic vocals whose true letters sit ~4-6 log-units
            // below blank.
            let silence = match scores.speech {
                Some(_) => frame[usize::from(NOTHING)],
                None => frame[usize::from(NOTHING)].max(frame[usize::from(SPACE)]),
            };
            let floor = silence - 7.5;
            (frame[usize::from(letter)] - rival.max(floor))
                .exp()
                .min(1.0)
        })
        .fold(0.0, f32::max)
}

impl Lattice {
    pub fn letter(&self, at: usize) -> u16 {
        self.letters[at]
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::scores::LETTERS;

    /// frames that are each surely one letter
    pub fn sure(sung: &[u16]) -> Scores {
        let mut scores = Scores::new(sung.len());
        for &letter in sung {
            let mut frame = vec![-12.0; LETTERS];
            frame[usize::from(letter)] = 0.0;
            scores.add(&frame, &[if letter == 0 { -9.0 } else { 9.0 }]);
        }
        scores.finish().unwrap()
    }

    fn lattice(parts: &[&[&[u16]]]) -> Lattice {
        let mut lattice = Lattice::default();
        for (line, ways) in parts.iter().enumerate() {
            let ways: Vec<Vec<u16>> = ways.iter().map(|way| way.to_vec()).collect();
            lattice.add(&ways, Some(line));
        }
        lattice
    }

    #[test]
    fn each_letter_is_found_where_it_is() {
        let scores = sure(&[0, 11, 11, 0, 12, 0, 0, 13, 13, 0]);
        assert_eq!(
            align(&scores, &lattice(&[&[&[11, 12, 13]]]), None).unwrap(),
            [Some((1, 3)), Some((4, 5)), Some((7, 9))]
        );
    }

    #[test]
    fn the_same_letter_twice_needs_a_gap() {
        assert_eq!(
            align(
                &sure(&[11, 11, 0, 11, 12]),
                &lattice(&[&[&[11, 11, 12]]]),
                None
            )
            .unwrap(),
            [Some((0, 2)), Some((3, 4)), Some((4, 5))]
        );
        assert_eq!(
            align(&sure(&[11, 11]), &lattice(&[&[&[11, 11]]]), None),
            Err(Unaligned::TooShort)
        );
        assert_eq!(
            align(&sure(&[11]), &Lattice::default(), None),
            Err(Unaligned::TooShort)
        );
    }

    #[test]
    fn the_way_it_is_sung_is_taken() {
        // the second of two ways, between what is only sung one way
        let parts: &[&[&[u16]]] = &[&[&[11]], &[&[20, 21], &[12, 13]], &[&[14]]];
        assert_eq!(
            align(&sure(&[11, 0, 12, 12, 13, 0, 14]), &lattice(parts), None).unwrap(),
            [
                Some((0, 1)),
                None,
                None,
                Some((2, 4)),
                Some((4, 5)),
                Some((6, 7))
            ]
        );
    }

    #[test]
    fn an_anchor_keeps_a_line_near_where_it_should_be() {
        // it is sung twice; alone, either will do
        let scores = sure(&[0, 11, 0, 0, 0, 0, 11, 0]);
        let near = |at: f32| {
            let anchor = Anchor {
                at,
                slack: 1.0,
                cost: 0.5,
                most: 5.0,
            };
            align(&scores, &lattice(&[&[&[11]]]), Some(&[anchor])).unwrap()[0].unwrap()
        };
        assert_eq!(near(1.0), (1, 2));
        assert_eq!(near(6.0), (6, 7));
        // but not where it isn't sung at all: it is worth more than is asked
        assert_eq!(near(3.0), (1, 2));
    }

    /// Times `align` on a song of about three and a half minutes whose lyrics
    /// may each be sung three ways, as Japanese lyrics are. Prints the median
    /// of several runs and a sum of the spans, to tell that nothing changed.
    /// Run with `cargo test --release -- --ignored align_timing --nocapture`.
    #[test]
    #[ignore]
    fn align_timing() {
        let mut seed = 0x2545_f491_4f6c_dd1d_u64;
        let mut next = |below: u64| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed % below
        };
        let (mut lattice, mut frames) = (Lattice::default(), Vec::new());
        for line in 0..60 {
            frames.extend(std::iter::repeat_n(0, 20));
            for piece in 0..12 {
                let ways: Vec<Vec<u16>> = (0..3)
                    .map(|_| (0..2 + next(3)).map(|_| 3 + next(90) as u16).collect())
                    .collect();
                let taken = &ways[next(3) as usize];
                for &letter in taken {
                    frames.extend([letter; 3]);
                    frames.extend(std::iter::repeat_n(0, 1 + next(2) as usize));
                }
                lattice.add(&ways, (piece == 0).then_some(line));
            }
        }
        frames.extend([0; 50]);
        let scores = sure(&frames);
        let mut times = Vec::new();
        let mut sum = 0;
        for _ in 0..9 {
            let begun = std::time::Instant::now();
            let spans = align(&scores, &lattice, None).unwrap();
            times.push(begun.elapsed().as_secs_f64() * 1e3);
            sum = spans
                .iter()
                .flatten()
                .map(|span| span.0 * 31 + span.1)
                .sum();
        }
        times.sort_by(f64::total_cmp);
        println!(
            "align: {} frames x {} letters: median {:.1} ms (min {:.1}, max {:.1}); spans {sum}",
            scores.frames(),
            lattice.len(),
            times[times.len() / 2],
            times[0],
            times[times.len() - 1]
        );
    }

    #[test]
    fn what_was_heard_is_surer_than_what_was_not() {
        let scores = sure(&[0, 11, 0, 12, 0]);
        assert!(confidence(&scores, 11, (1, 2)) > 0.95);
        assert!(confidence(&scores, 13, (1, 2)) < 0.05);
    }

    #[test]
    fn silence_and_unknown_markers_do_not_penalize_confidence() {
        // w2v-BERT: UNKNOWN(2) spikes above real letter 11
        let mut scores = Scores::new(1);
        let mut frame = vec![-12.0; LETTERS];
        frame[usize::from(crate::scores::UNKNOWN)] = 0.0;
        frame[11] = -2.0;
        scores.add(&frame, &[5.0]);
        let scores = scores.finish().unwrap();
        assert!(confidence(&scores, 11, (0, 1)) > 0.99);

        // HuBERT: pau(46) / sil(47) / UNK(1) spike above real phoneme 4 ('a')
        let mut hframe = vec![-12.0; Voice::Hubert.labels()];
        hframe[1] = 0.0;
        hframe[46] = 1.0;
        hframe[47] = 2.0;
        hframe[4] = -3.0;
        let hscores = Scores::speech(Voice::Hubert, hframe).unwrap();
        assert!(confidence(&hscores, 4, (0, 1)) > 0.99);
    }

    #[test]
    fn blank_noise_frame_does_not_inflate_confidence() {
        let mut scores = Scores::new(1);
        let mut frame = vec![-12.0; LETTERS];
        frame[usize::from(NOTHING)] = 0.0;
        frame[11] = -11.0; // highest real letter, yet p ~= 1.6e-5 vs blank
        scores.add(&frame, &[-9.0]);
        let scores = scores.finish().unwrap();
        assert!(confidence(&scores, 11, (0, 1)) < 0.05);
    }

    #[test]
    fn workspace_reuse_matches_fresh_alignment() {
        let scores = sure(&[0, 11, 11, 0, 12, 0, 13, 13, 0]);
        let lat = lattice(&[&[&[11, 12, 13]]]);
        let mut ws = Workspace::default();
        let a = align_with_workspace(&scores, &lat, None, &mut ws).unwrap();
        let b = align_with_workspace(&scores, &lat, None, &mut ws).unwrap();
        assert_eq!(a, b);
        assert_eq!(a, align(&scores, &lat, None).unwrap());
    }
}
