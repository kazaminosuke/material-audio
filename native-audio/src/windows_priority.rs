// SPDX-License-Identifier: GPL-3.0-or-later
// Swiftify, Copyright (C) 2026  shred0s
// Adapted 2026-12-13 from TheFoxyyDev's Windows audio scheduling change:
// https://github.com/swiftify-org/swiftify/commit/671eaef3a713a37676a955b402701c0e21b69fa2
// Share the device path, use typed Win32 calls, limit boosts to dedicated
// audio threads, and never request TIME_CRITICAL or change process policy.

use std::{mem::size_of_val, ptr, thread};

use windows::{
    Win32::{
        Foundation::HANDLE,
        System::Threading::{
            AVRT_PRIORITY_HIGH, AvRevertMmThreadCharacteristics, AvSetMmThreadCharacteristicsW,
            AvSetMmThreadPriority, GetCurrentThread, SetThreadInformation, SetThreadPriority,
            THREAD_POWER_THROTTLING_CURRENT_VERSION, THREAD_POWER_THROTTLING_EXECUTION_SPEED,
            THREAD_POWER_THROTTLING_STATE, THREAD_PRIORITY_ABOVE_NORMAL, THREAD_PRIORITY_HIGHEST,
            ThreadPowerThrottling,
        },
    },
    core::w,
};

/// Opt only the calling thread out of EcoQoS. Older systems can reject
/// ThreadPowerThrottling; no scheduling request is required for playback.
fn audio_thread() -> HANDLE {
    let state = THREAD_POWER_THROTTLING_STATE {
        Version: THREAD_POWER_THROTTLING_CURRENT_VERSION,
        ControlMask: THREAD_POWER_THROTTLING_EXECUTION_SPEED,
        StateMask: 0,
    };
    // SAFETY: the state type matches ThreadPowerThrottling, and its pointer
    // stays valid throughout the call. The pseudo-handle is used locally.
    unsafe {
        let thread = GetCurrentThread();
        let _ = SetThreadInformation(
            thread,
            ThreadPowerThrottling,
            ptr::from_ref(&state).cast(),
            size_of_val(&state) as u32,
        );
        thread
    }
}

pub(crate) struct OutputPriority {
    task: HANDLE,
    owner: thread::ThreadId,
}

impl Drop for OutputPriority {
    fn drop(&mut self) {
        // CPAL 0.16 WASAPI owns and drops the callback on its render thread.
        // Never pass the task back on a different thread, even if that changes.
        if thread::current().id() == self.owner {
            // SAFETY: this is the successful registration on the calling thread.
            unsafe {
                let _ = AvRevertMmThreadCharacteristics(self.task);
            }
        }
    }
}

/// CPAL 0.16 passes a thread ID as a HANDLE in the default WASAPI backend.
/// Prefer MMCSS, falling back to a regular, non-real-time priority.
pub(crate) fn promote_output_thread() -> Option<OutputPriority> {
    let thread = audio_thread();
    let mut index = 0;
    // SAFETY: w! provides a NUL-terminated task name, the index is writable
    // and each call uses a valid handle belonging to the calling thread.
    unsafe {
        if let Ok(task) = AvSetMmThreadCharacteristicsW(w!("Pro Audio"), &mut index) {
            let _ = AvSetMmThreadPriority(task, AVRT_PRIORITY_HIGH);
            Some(OutputPriority {
                task,
                owner: thread::current().id(),
            })
        } else {
            let _ = SetThreadPriority(thread, THREAD_PRIORITY_HIGHEST);
            None
        }
    }
}

/// Only for dedicated decoder threads, not the async runtime or UI. Reusing
/// the same worker across tracks does not require repeated scheduling calls.
pub fn promote_decoder_thread() {
    thread_local! {
        static PROMOTED: () = {
            // SAFETY: the pseudo-handle refers to this dedicated decoder thread.
            unsafe {
                let _ = SetThreadPriority(audio_thread(), THREAD_PRIORITY_ABOVE_NORMAL);
            }
        };
    }
    PROMOTED.with(|_| ());
}
