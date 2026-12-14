// SPDX-License-Identifier: GPL-3.0-or-later

//! The bounded PCM handoff between a decode/DSP worker and a device callback.

use std::{
    collections::VecDeque,
    io,
    sync::{
        Condvar, Mutex, MutexGuard, OnceLock, PoisonError, TryLockError,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use rtrb::{Consumer, Producer, RingBuffer};

const CLOCK_SPANS: usize = 64;
const WORK_FRAMES: usize = 512;
const LATE_BLOCKS: usize = 8;
/// Recent differences between where the device said a block would play and
/// where the blocks before it put it, kept to find the timing noise floor.
const CLOCK_WINDOW: usize = 32;
/// The fewest differences that may move a continuous clock.
const CLOCK_SETTLE: usize = 8;
/// Smaller disagreements are left alone, so contiguous blocks stay contiguous.
const CLOCK_DEADBAND: f64 = 0.000_3;
/// How far one block may move a continuous clock.
const CLOCK_SLEW: f64 = 0.000_5;
/// A difference this large is a real discontinuity, such as a stalled or
/// restarted device, and is taken at once.
const CLOCK_JUMP: f64 = 0.050;

#[derive(Clone, Copy, Default)]
pub struct PcmFrame {
    pub stereo: [f32; 2],
    /// Position in the recording immediately after this frame.
    pub media_end: Duration,
}

/// The frames cross on a lock-free ring, so neither the worker filling it nor
/// a thread asking for the position can make the device callback miss them.
pub struct RenderQueue {
    rate: u32,
    writer: Mutex<Option<Producer<PcmFrame>>>,
    /// Only the device callback locks this.
    reader: Mutex<Reader>,
    clock: Mutex<PresentationClock>,
    produced: AtomicU64,
    /// Set after the last frame was counted in `produced`.
    finished: AtomicBool,
    starved: AtomicBool,
    input_error: OnceLock<io::ErrorKind>,
    cancelled: Mutex<bool>,
    wake: Condvar,
}

struct Reader {
    frames: Consumer<PcmFrame>,
    late: Late,
    /// Device frames that went out silent since the last block, because the
    /// queue had nothing ready for them.
    silence: u64,
}

/// Blocks handed to the device that the clock, then being read, has yet to
/// hear of.
#[derive(Default)]
struct Late {
    blocks: [Option<Block>; LATE_BLOCKS],
    count: usize,
}

#[derive(Clone, Copy)]
struct Block {
    frames: u64,
    /// Device frames the block spans: its own and any silence merged into it.
    device_frames: u64,
    /// Silent device frames played between the previous block and this one.
    lead_silence: u64,
    media_end: Duration,
    at: Instant,
    latency: Option<Duration>,
}

impl Late {
    fn push(&mut self, block: Block) {
        if let Some(slot) = self.blocks.get_mut(self.count) {
            *slot = Some(block);
            self.count += 1;
        } else if let Some(Some(last)) = self.blocks.last_mut() {
            // Only the start of the first block is used; silence inside the
            // merged run is still device time.
            last.frames += block.frames;
            last.device_frames += block.lead_silence + block.device_frames;
            last.media_end = block.media_end;
        }
    }

    fn tell(&mut self, clock: &mut PresentationClock, rate: u32) {
        for slot in &mut self.blocks[..self.count] {
            if let Some(block) = slot.take() {
                clock.submit(block, rate);
            }
        }
        self.count = 0;
    }
}

/// How `RenderQueue::render_with` puts its frames into the device buffer.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mix {
    Replace,
    Add,
}

#[derive(Clone, Copy)]
pub struct RenderPosition {
    pub submitted: Duration,
    pub audible: Option<Duration>,
    pub latency: Option<Duration>,
    pub exhausted: bool,
    pub drained: bool,
    pub starved: bool,
    pub input_error: Option<io::ErrorKind>,
}

impl RenderQueue {
    pub fn new(rate: u32, capacity_frames: usize, from: Duration) -> Self {
        assert!(rate > 0);
        let (writer, frames) = RingBuffer::new(capacity_frames.max(2 * WORK_FRAMES));
        Self {
            rate,
            writer: Mutex::new(Some(writer)),
            reader: Mutex::new(Reader {
                frames,
                late: Late::default(),
                silence: 0,
            }),
            clock: Mutex::new(PresentationClock::new(from)),
            produced: AtomicU64::new(0),
            finished: AtomicBool::new(false),
            starved: AtomicBool::new(true),
            input_error: OnceLock::new(),
            cancelled: Mutex::new(false),
            wake: Condvar::new(),
        }
    }

    /// Runs on a worker. The source fills a block, or returns a shorter block
    /// at EOF. It may block or allocate without tying up the audio callback.
    /// Each queue has one producer. Frames carry monotonic media positions.
    pub fn produce(
        &self,
        mut read: impl FnMut(&mut [PcmFrame]) -> usize,
        terminal_error: impl FnOnce() -> Option<io::ErrorKind>,
    ) {
        let Some(mut writer) = lock(&self.writer).take() else {
            return;
        };
        let mut decoded = [PcmFrame::default(); WORK_FRAMES];
        loop {
            let mut cancelled = lock(&self.cancelled);
            while !*cancelled && writer.slots() < WORK_FRAMES {
                // The device callback does not wake or wait on an OS primitive.
                (cancelled, _) = self
                    .wake
                    .wait_timeout(cancelled, Duration::from_millis(3))
                    .unwrap_or_else(PoisonError::into_inner);
            }
            if *cancelled {
                return;
            }
            drop(cancelled);

            let count = read(&mut decoded);
            if *lock(&self.cancelled) {
                return;
            }
            let (pushed, _) = writer.push_partial_slice(&decoded[..count]);
            debug_assert_eq!(pushed.len(), count);
            self.produced.fetch_add(count as u64, Ordering::Release);
            if count < decoded.len() {
                if let Some(kind) = terminal_error() {
                    let _ = self.input_error.set(kind);
                }
                self.finished.store(true, Ordering::Release);
                return;
            }
        }
    }

    pub fn cancel(&self) {
        *lock(&self.cancelled) = true;
        self.wake.notify_one();
    }

    pub fn resume(&self, paused_at: Instant, now: Instant) {
        lock(&self.clock).resume(paused_at, now);
    }

    pub fn position(&self, paused_at: Option<Instant>) -> RenderPosition {
        let finished = self.finished.load(Ordering::Acquire);
        let produced = self.produced.load(Ordering::Acquire);
        let clock = lock(&self.clock);
        let at = paused_at.unwrap_or_else(Instant::now);
        let exhausted = finished && clock.frames == produced;
        RenderPosition {
            submitted: clock.submitted,
            audible: clock.audible(at),
            latency: clock.latency,
            exhausted,
            drained: exhausted && clock.spans.back().is_none_or(|span| span.end <= at),
            starved: self.starved.load(Ordering::Relaxed),
            input_error: self.input_error.get().copied(),
        }
    }

    /// How many frames are ready to be rendered, for a test that stands in
    /// for the device: asking takes the lock the device's callback needs.
    #[doc(hidden)]
    pub fn buffered(&self) -> usize {
        lock(&self.reader).frames.slots()
    }

    /// Copies into an already silent stereo buffer, as much of it as has been
    /// decoded. This path neither allocates nor waits.
    pub fn render(&self, output: &mut [f32], gain: f32, at: Instant, latency: Option<Duration>) {
        self.render_with(output, |_| gain, Mix::Replace, at, latency);
    }

    /// Like `render`, with a gain for each device frame (by its index in
    /// `output`), either replacing what `output` holds or added to it, so
    /// two queues can share one buffer in a crossfade. Frames at zero gain
    /// are consumed without being heard.
    pub fn render_with(
        &self,
        output: &mut [f32],
        gain: impl Fn(usize) -> f32,
        mix: Mix,
        at: Instant,
        latency: Option<Duration>,
    ) {
        let mut reader = match self.reader.try_lock() {
            Ok(reader) => reader,
            Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
            Err(TryLockError::WouldBlock) => return,
        };
        let Reader {
            frames,
            late,
            silence,
        } = &mut *reader;
        let (output, _) = output.as_chunks_mut::<2>();
        // Read first: what a producer adds before it finishes is then seen.
        let finished = self.finished.load(Ordering::Acquire);
        let count = output.len().min(frames.slots());
        let mut media_end = None;
        if let Ok(chunk) = frames.read_chunk(count) {
            for (index, (device, frame)) in output.iter_mut().zip(chunk).enumerate() {
                let [left, right] = frame.stereo;
                let gain = gain(index);
                let played = if gain == 0.0 {
                    [0.0; 2]
                } else {
                    [left * gain, right * gain]
                };
                *device = match mix {
                    Mix::Replace => played,
                    Mix::Add => [device[0] + played[0], device[1] + played[1]],
                };
                media_end = Some(frame.media_end);
            }
        }
        if let Some(media_end) = media_end {
            late.push(Block {
                frames: count as u64,
                device_frames: count as u64,
                lead_silence: std::mem::take(silence),
                media_end,
                at,
                latency,
            });
        }
        // What the queue could not fill still plays, as silence.
        *silence = silence.saturating_add((output.len() - count) as u64);
        if late.count > 0
            && let Ok(mut clock) = self.clock.try_lock()
        {
            late.tell(&mut clock, self.rate);
        }
        self.starved
            .store(count < output.len() && !finished, Ordering::Relaxed);
    }
}

struct PresentationClock {
    /// Frames handed to the device.
    frames: u64,
    submitted: Duration,
    latency: Option<Duration>,
    spans: VecDeque<Span>,
    /// Where the device said recent blocks would play, less where the blocks
    /// before them put them, in seconds. A late callback can only make the
    /// first larger, so the smallest of these is the least disturbed.
    residuals: [f64; CLOCK_WINDOW],
    measured: usize,
    /// The next block starts afresh from the device's own estimate, as after
    /// a pause.
    rebase: bool,
}

struct Span {
    from: Duration,
    to: Duration,
    start: Instant,
    end: Instant,
    estimated: bool,
}

/// `a - b` in seconds, negative where `a` is earlier.
fn signed_seconds(a: Instant, b: Instant) -> f64 {
    match a.checked_duration_since(b) {
        Some(ahead) => ahead.as_secs_f64(),
        None => -b.duration_since(a).as_secs_f64(),
    }
}

fn shifted(at: Instant, seconds: f64) -> Instant {
    let by = Duration::from_secs_f64(seconds.abs());
    if seconds >= 0.0 {
        at.checked_add(by).unwrap_or(at)
    } else {
        at.checked_sub(by).unwrap_or(at)
    }
}

impl PresentationClock {
    fn new(from: Duration) -> Self {
        Self {
            frames: 0,
            submitted: from,
            latency: None,
            spans: VecDeque::with_capacity(CLOCK_SPANS),
            residuals: [0.0; CLOCK_WINDOW],
            measured: 0,
            rebase: true,
        }
    }

    /// Where a block that the device estimates at `proposed` starts. Blocks
    /// play back to back, so the one before predicts it exactly but for the
    /// device clock's drift against ours; the estimate itself is late by
    /// however long the callback was kept from asking. Following the floor of
    /// the difference corrects drift either way without taking on the
    /// callback's lateness, which a running maximum would keep for good.
    fn place(&mut self, proposed: Instant, lead_silence: u64, rate: u32) -> Instant {
        let predicted = match self.spans.back() {
            Some(span) if span.estimated && !self.rebase => {
                span.end.checked_add(frame_time(lead_silence, rate))
            }
            _ => None,
        };
        self.rebase = false;
        let Some(predicted) = predicted else {
            self.measured = 0;
            return proposed;
        };
        let residual = signed_seconds(proposed, predicted);
        if residual > CLOCK_JUMP {
            self.measured = 0;
            return proposed;
        }
        self.residuals[self.measured % CLOCK_WINDOW] = residual;
        self.measured += 1;
        let count = self.measured.min(CLOCK_WINDOW);
        if count < CLOCK_SETTLE {
            return predicted;
        }
        let floor = self.residuals[..count]
            .iter()
            .copied()
            .fold(f64::INFINITY, f64::min);
        let correction = if count == CLOCK_WINDOW && floor < -CLOCK_JUMP {
            // a whole window early: the device's latency changed
            floor
        } else if floor.abs() > CLOCK_DEADBAND {
            floor.clamp(-CLOCK_SLEW, CLOCK_SLEW)
        } else {
            0.0
        };
        if correction == 0.0 {
            return predicted;
        }
        for kept in &mut self.residuals[..count] {
            *kept -= correction;
        }
        shifted(predicted, correction)
    }

    fn submit(&mut self, block: Block, rate: u32) {
        let Block {
            frames,
            device_frames,
            lead_silence,
            media_end,
            at,
            latency,
        } = block;
        self.frames += frames;
        let estimate = latency.and_then(|delay| at.checked_add(delay));
        let start = match estimate {
            Some(proposed) => self.place(proposed, lead_silence, rate),
            // Without an estimate the spans only order the blocks.
            None => self.spans.back().map_or(at, |span| span.end.max(at)),
        };
        let end = start
            .checked_add(frame_time(device_frames, rate))
            .unwrap_or(start);
        let to = self.submitted.max(media_end);
        let span = Span {
            from: self.submitted,
            to,
            start,
            end,
            estimated: estimate.is_some(),
        };
        self.submitted = to;
        self.latency = latency.filter(|_| estimate.is_some());
        if self.spans.len() == CLOCK_SPANS {
            // The oldest span may go once a later one has begun: no one asks
            // for a time before this callback. With a latency longer than
            // the spans cover, every kept span is still ahead, so the newest
            // two share one span rather than lose the one being heard.
            if self.spans.get(1).is_some_and(|next| next.start <= at) {
                self.spans.pop_front();
            } else if let Some(back) = self.spans.back_mut()
                && back.estimated == span.estimated
            {
                back.to = span.to;
                back.end = span.end.max(back.end);
                return;
            } else {
                self.spans.pop_front();
            }
        }
        self.spans.push_back(span);
    }

    fn audible(&self, at: Instant) -> Option<Duration> {
        let span = self.spans.iter().rev().find(|span| span.start <= at)?;
        if !span.estimated {
            return None;
        }
        if at >= span.end {
            return Some(span.to);
        }
        let elapsed = at.duration_since(span.start).as_secs_f64();
        let total = span.end.duration_since(span.start).as_secs_f64();
        Some(span.from + (span.to - span.from).mul_f64(elapsed / total))
    }

    fn resume(&mut self, paused_at: Instant, resumed_at: Instant) {
        let paused_for = resumed_at.saturating_duration_since(paused_at);
        for span in self
            .spans
            .iter_mut()
            .rev()
            .take_while(|span| span.end > paused_at)
        {
            if let (Some(start), Some(end)) = (
                span.start.checked_add(paused_for),
                span.end.checked_add(paused_for),
            ) {
                span.start = start;
                span.end = end;
            }
        }
        // A restarted device may take longer than the pause to play again.
        self.rebase = true;
    }
}

pub fn frame_time(frames: u64, rate: u32) -> Duration {
    let rate = u64::from(rate);
    Duration::from_secs(frames / rate)
        + Duration::from_nanos((frames % rate) * 1_000_000_000 / rate)
}

/// For a device callback: a mutex that others only ever hold for a few
/// instructions, without sleeping for it.
pub fn lock_soon<T>(mutex: &Mutex<T>) -> Option<MutexGuard<'_, T>> {
    for _ in 0..2_000 {
        match mutex.try_lock() {
            Ok(guard) => return Some(guard),
            Err(TryLockError::Poisoned(poisoned)) => return Some(poisoned.into_inner()),
            Err(TryLockError::WouldBlock) => std::hint::spin_loop(),
        }
    }
    None
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn callback_uses_committed_frames_and_leaves_underrun_as_silence() {
        let buffer = RenderQueue::new(1_000, 512, Duration::from_millis(500));
        buffer.produce(
            |pcm| {
                pcm[0] = PcmFrame {
                    stereo: [0.5, -0.5],
                    media_end: Duration::from_millis(502),
                };
                1
            },
            || None,
        );

        let mut output = [0.0; 4];
        let now = Instant::now();
        buffer.render(&mut output, 1.0, now, Some(Duration::from_millis(10)));
        assert_eq!(output, [0.5, -0.5, 0.0, 0.0]);
        let queued = buffer.position(Some(now));
        assert_eq!(queued.submitted, Duration::from_millis(502));
        assert_eq!(queued.audible, None);
        assert!(queued.exhausted && !queued.drained);
        let played = buffer.position(Some(now + Duration::from_millis(11)));
        assert_eq!(played.audible, Some(Duration::from_millis(502)));
        assert!(played.drained);
    }

    #[test]
    fn a_busy_clock_costs_no_audio_and_hears_of_it_later() {
        let buffer = RenderQueue::new(1_000, 512, Duration::ZERO);
        let mut made = 0;
        buffer.produce(
            |pcm| {
                for frame in &mut pcm[..40] {
                    made += 1;
                    *frame = PcmFrame {
                        stereo: [0.5; 2],
                        media_end: frame_time(made, 1_000),
                    };
                }
                40
            },
            || None,
        );
        let now = Instant::now();
        let mut output = [0.0; 4];
        {
            let _busy = lock(&buffer.clock);
            // more callbacks than are kept apart
            for _ in 0..LATE_BLOCKS + 4 {
                output.fill(0.0);
                buffer.render(&mut output, 1.0, now, Some(Duration::ZERO));
                assert_eq!(output, [0.5; 4]);
            }
        }
        let before = buffer.position(Some(now));
        assert_eq!(before.submitted, Duration::ZERO);
        let mut rest = [0.0; 40];
        buffer.render(&mut rest, 1.0, now, Some(Duration::ZERO));
        assert_eq!(rest[31], 0.5);
        assert_eq!(rest[32], 0.0);
        let after = buffer.position(Some(now + Duration::from_millis(40)));
        assert_eq!(after.submitted, Duration::from_millis(40));
        assert!(after.exhausted && after.drained);
    }

    #[test]
    fn nothing_is_lost_while_the_worker_and_the_ui_are_busy() {
        use std::sync::Arc;

        const FRAMES: u64 = 200_000;
        let queue = Arc::new(RenderQueue::new(48_000, 4_096, Duration::ZERO));
        let producer = Arc::clone(&queue);
        let worker = std::thread::spawn(move || {
            let mut made = 0;
            producer.produce(
                |out| {
                    let count = out.len().min((FRAMES - made) as usize);
                    for frame in &mut out[..count] {
                        made += 1;
                        *frame = PcmFrame {
                            stereo: [made as f32; 2],
                            media_end: frame_time(made, 48_000),
                        };
                    }
                    count
                },
                || None,
            );
        });
        let watched = Arc::clone(&queue);
        let watcher = std::thread::spawn(move || while !watched.position(None).exhausted {});
        let mut output = [0.0; 256];
        let mut next = 1.0;
        while next <= FRAMES as f32 {
            output.fill(0.0);
            queue.render(&mut output, 1.0, Instant::now(), None);
            // what there is comes whole and in order, then silence
            let mut ended = false;
            for frame in output.as_chunks::<2>().0 {
                if frame[0] == 0.0 {
                    ended = true;
                } else {
                    assert!(!ended);
                    assert_eq!(frame[0], next);
                    next += 1.0;
                }
            }
        }
        // the last block may have met a busy clock
        while !queue.position(None).exhausted {
            queue.render(&mut output, 1.0, Instant::now(), None);
        }
        worker.join().unwrap();
        watcher.join().unwrap();
    }

    #[test]
    fn clock_maps_speed_changes_and_pauses_without_advancing_on_silence() {
        let now = Instant::now();
        let mut clock = PresentationClock::new(Duration::from_millis(300));
        clock.submit(
            Block {
                frames: 20,
                device_frames: 20,
                lead_silence: 0,
                media_end: Duration::from_millis(340),
                at: now,
                latency: Some(Duration::from_millis(10)),
            },
            1_000,
        );
        let paused = now + Duration::from_millis(15);
        let resumed = now + Duration::from_millis(60);
        assert_eq!(clock.audible(paused), Some(Duration::from_millis(310)));
        clock.resume(paused, resumed);
        assert_eq!(clock.audible(resumed), Some(Duration::from_millis(310)));
        clock.submit(
            Block {
                frames: 20,
                device_frames: 20,
                lead_silence: 0,
                media_end: Duration::from_millis(350),
                at: now + Duration::from_millis(90),
                latency: Some(Duration::ZERO),
            },
            1_000,
        );
        assert_eq!(
            clock.audible(now + Duration::from_millis(80)),
            Some(Duration::from_millis(340))
        );
        assert_eq!(
            clock.audible(now + Duration::from_millis(100)),
            Some(Duration::from_millis(345))
        );
    }

    #[test]
    fn two_queues_mix_into_one_buffer_with_their_own_gains() {
        let queue = |value: f32| {
            let queue = RenderQueue::new(1_000, 512, Duration::ZERO);
            queue.produce(
                |out| {
                    for (index, frame) in out.iter_mut().take(4).enumerate() {
                        *frame = PcmFrame {
                            stereo: [value, -value],
                            media_end: frame_time(index as u64 + 1, 1_000),
                        };
                    }
                    4
                },
                || None,
            );
            queue
        };
        let (outgoing, incoming) = (queue(1.0), queue(0.5));
        let mut output = [0.0; 8];
        let now = Instant::now();
        incoming.render_with(
            &mut output,
            |index| index as f32 / 4.0,
            Mix::Replace,
            now,
            None,
        );
        outgoing.render_with(
            &mut output,
            |index| 1.0 - index as f32 / 4.0,
            Mix::Add,
            now,
            None,
        );
        let left: Vec<f32> = output.iter().step_by(2).copied().collect();
        assert_eq!(left, vec![1.0, 0.875, 0.75, 0.625]);
        assert_eq!(output[1], -1.0);
        assert!(outgoing.position(None).exhausted && incoming.position(None).exhausted);
    }

    #[test]
    fn muting_consumes_frames_and_masks_nonfinite_pcm() {
        let buffer = RenderQueue::new(48_000, 512, Duration::ZERO);
        buffer.produce(
            |out| {
                out[0] = PcmFrame {
                    stereo: [0.5, f32::NAN],
                    media_end: frame_time(1, 48_000),
                };
                1
            },
            || Some(io::ErrorKind::TimedOut),
        );
        let mut output = [1.0; 2];
        buffer.render(&mut output, 0.0, Instant::now(), None);
        assert_eq!(output, [0.0; 2]);
        let snapshot = buffer.position(None);
        assert_eq!(snapshot.submitted, Duration::from_nanos(20_833));
        assert_eq!(snapshot.input_error, Some(io::ErrorKind::TimedOut));
    }
    /// A device that pulls `period` frames at a time from a queue and reports
    /// a constant output delay; each callback learns of it `late(n)` after it
    /// actually asked. The device's crystal runs `ppm` fast against ours.
    /// `run` returns the clock's worst error against what is really being
    /// heard, over the queries made after `settle`, and how many queries it
    /// could not answer.
    struct FakeDevice {
        rate: u32,
        period: u64,
        latency: Duration,
        ppm: f64,
    }

    impl FakeDevice {
        fn run(&self, seconds: f64, settle: f64, late: impl Fn(u64) -> Duration) -> (f64, usize) {
            let base = Instant::now();
            let mut clock = PresentationClock::new(Duration::ZERO);
            let device_rate = f64::from(self.rate) * (1.0 + self.ppm * 1e-6);
            let callbacks = (seconds * f64::from(self.rate) / self.period as f64) as u64;
            let mut played = 0u64;
            let mut media = 0u64;
            let mut worst = 0.0f64;
            let mut missing = 0;
            for n in 0..callbacks {
                let asked = played as f64 / device_rate;
                media += self.period;
                clock.submit(
                    Block {
                        frames: self.period,
                        device_frames: self.period,
                        lead_silence: 0,
                        media_end: frame_time(media, self.rate),
                        at: base + Duration::from_secs_f64(asked) + late(n),
                        latency: Some(self.latency),
                    },
                    self.rate,
                );
                played += self.period;
                if asked < settle {
                    continue;
                }
                // ask a little after the callback, as the interface does
                let query = asked + 0.001;
                let Some(audible) = clock.audible(base + Duration::from_secs_f64(query)) else {
                    missing += 1;
                    continue;
                };
                // what was really heard then; without starvation every device
                // frame carries the media frame of the same number
                let device_frame = ((query - self.latency.as_secs_f64()) * device_rate).max(0.0);
                let truth = device_frame / f64::from(self.rate);
                let error = (audible.as_secs_f64() - truth).abs();
                if std::env::var_os("CLOCK_PROBE").is_some() && error > worst {
                    eprintln!("{n}: {error:.6}");
                }
                worst = worst.max(error);
            }
            (worst, missing)
        }
    }

    #[test]
    fn long_output_delays_keep_the_heard_span_at_every_rate() {
        for rate in [44_100, 48_000, 96_000, 192_000] {
            for latency_ms in [5, 40, 181, 360, 500] {
                let device = FakeDevice {
                    rate,
                    period: 256,
                    latency: Duration::from_millis(latency_ms),
                    ppm: 0.0,
                };
                let (worst, missing) = device.run(3.0, 0.6, |_| Duration::ZERO);
                assert_eq!(missing, 0, "{rate} Hz, {latency_ms} ms");
                assert!(worst < 0.000_5, "{rate} Hz, {latency_ms} ms: {worst}");
            }
        }
    }

    #[test]
    fn late_callbacks_do_not_leave_the_clock_late() {
        let device = FakeDevice {
            rate: 48_000,
            period: 256,
            latency: Duration::from_millis(40),
            ppm: 0.0,
        };
        // one 15 ms stall early on, then everyday 0-3 ms scheduling noise
        let noise = |n: u64| {
            if n == 40 {
                return Duration::from_millis(15);
            }
            let hash = n.wrapping_mul(0x9E37_79B9_7F4A_7C15) >> 40;
            Duration::from_micros(hash % 3_000)
        };
        let (worst, missing) = device.run(20.0, 2.0, noise);
        assert_eq!(missing, 0);
        assert!(worst < 0.001, "{worst}");
    }

    #[test]
    fn the_device_clock_drifting_either_way_is_followed() {
        for ppm in [-200.0, 100.0, 200.0] {
            let device = FakeDevice {
                rate: 48_000,
                period: 512,
                latency: Duration::from_millis(30),
                ppm,
            };
            let (worst, missing) = device.run(600.0, 1.0, |_| Duration::ZERO);
            assert_eq!(missing, 0);
            assert!(worst < 0.002, "{ppm} ppm: {worst}");
        }
    }

    #[test]
    fn silence_from_an_empty_queue_delays_what_follows() {
        let rate = 1_000;
        let mut clock = PresentationClock::new(Duration::ZERO);
        let now = Instant::now();
        let latency = Some(Duration::from_millis(100));
        // 10 ms heard, then 30 ms of silence the queue could not fill
        clock.submit(
            Block {
                frames: 10,
                device_frames: 10,
                lead_silence: 0,
                media_end: Duration::from_millis(10),
                at: now,
                latency,
            },
            rate,
        );
        clock.submit(
            Block {
                frames: 10,
                device_frames: 10,
                lead_silence: 30,
                media_end: Duration::from_millis(20),
                at: now + Duration::from_millis(40),
                latency,
            },
            rate,
        );
        let at = |ms| clock.audible(now + Duration::from_millis(ms));
        assert_eq!(at(105), Some(Duration::from_millis(5)));
        // the silence holds the position
        assert_eq!(at(125), Some(Duration::from_millis(10)));
        assert_eq!(at(145), Some(Duration::from_millis(15)));
    }

    #[test]
    fn a_queue_that_runs_short_counts_its_silence_as_device_time() {
        let buffer = RenderQueue::new(1_000, 512, Duration::ZERO);
        let mut made = 0;
        let mut supply = |count: u64| {
            buffer.produce(
                |pcm| {
                    for frame in &mut pcm[..count as usize] {
                        made += 1;
                        *frame = PcmFrame {
                            stereo: [0.5; 2],
                            media_end: frame_time(made, 1_000),
                        };
                    }
                    count as usize
                },
                || None,
            );
        };
        supply(5);
        let now = Instant::now();
        let latency = Some(Duration::from_millis(50));
        let mut output = [0.0; 20];
        // 5 frames then 5 silent ones
        buffer.render(&mut output, 1.0, now, latency);
        let later = buffer.position(Some(now + Duration::from_millis(58)));
        assert_eq!(later.audible, Some(Duration::from_millis(5)));
    }
}
