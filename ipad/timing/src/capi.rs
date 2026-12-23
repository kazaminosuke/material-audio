// SPDX-License-Identifier: GPL-3.0-or-later
//! `include/swiftify_timing.h`

use std::{
    ffi::{CStr, CString, c_char, c_void},
    panic::{AssertUnwindSafe, catch_unwind},
    ptr, slice,
};

use crate::Timing;

type Progress = unsafe extern "C" fn(context: *mut c_void, value: f32);

#[unsafe(no_mangle)]
pub extern "C" fn swiftify_timing_new() -> *mut Timing {
    Box::into_raw(Box::default())
}

/// # Safety
/// `timing` came from `swiftify_timing_new` and nothing runs on it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_timing_free(timing: *mut Timing) {
    if !timing.is_null() {
        // SAFETY: by the contract, this is the only owner left.
        drop(unsafe { Box::from_raw(timing) });
    }
}

/// # Safety
/// `timing` came from `swiftify_timing_new` and has not been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_timing_cancel(timing: *const Timing) {
    // SAFETY: by the contract.
    if let Some(timing) = unsafe { timing.as_ref() } {
        timing.cancel();
    }
}

/// # Safety
/// As the header says: `request` ends in NUL, `samples` holds `count` values and
/// `ok` can be written.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn swiftify_timing_run(
    timing: *const Timing,
    request: *const c_char,
    samples: *const i16,
    count: usize,
    progress: Option<Progress>,
    context: *mut c_void,
    ok: *mut bool,
) -> *mut c_char {
    let answer = catch_unwind(AssertUnwindSafe(|| {
        if timing.is_null() || request.is_null() || (samples.is_null() && count > 0) {
            return Err("request".to_owned());
        }
        // SAFETY: not null, and valid for the call by the contract.
        let (timing, request) = unsafe { (&*timing, CStr::from_ptr(request)) };
        let request = request.to_str().map_err(|_| "request".to_owned())?;
        let pcm = if count == 0 {
            &[][..]
        } else {
            // SAFETY: `count` readable values by the contract.
            unsafe { slice::from_raw_parts(samples, count) }
        };
        timing
            .run(request, pcm, |value| {
                if let Some(progress) = progress {
                    // SAFETY: the caller's own function with its own context.
                    unsafe { progress(context, value) }
                }
            })
            .map(|value| value.to_string())
    }))
    .unwrap_or_else(|_| Err("crashed".to_owned()));
    if !ok.is_null() {
        // SAFETY: writable by the contract.
        unsafe { *ok = answer.is_ok() };
    }
    CString::new(answer.unwrap_or_else(|reason| reason)).map_or(ptr::null_mut(), CString::into_raw)
}
