//! Resident memory of the current host process, excluding separate WebView processes.

#[cfg(target_os = "macos")]
pub fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[link(name = "proc")]
    unsafe extern "C" {
        fn proc_pidinfo(pid: i32, flavor: i32, arg: u64, buffer: *mut c_void, size: i32) -> i32;
    }
    // Darwin PROC_PIDTASKINFO starts with virtual size and resident size (both uint64_t).
    let mut data = [0u64; 64];
    let used = unsafe {
        proc_pidinfo(
            std::process::id() as i32,
            4,
            0,
            data.as_mut_ptr().cast(),
            std::mem::size_of_val(&data) as i32,
        )
    };
    (used >= 16 && data[1] > 0).then_some(data[1])
}

#[cfg(target_os = "windows")]
pub fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        faults: u32,
        peak_working_set: usize,
        working_set: usize,
        pool_paged_peak: usize,
        pool_paged: usize,
        pool_nonpaged_peak: usize,
        pool_nonpaged: usize,
        pagefile: usize,
        peak_pagefile: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> *mut c_void;
    }
    #[link(name = "psapi")]
    unsafe extern "system" {
        fn GetProcessMemoryInfo(handle: *mut c_void, counters: *mut Counters, size: u32) -> i32;
    }
    let size = std::mem::size_of::<Counters>() as u32;
    let mut c = Counters {
        cb: size,
        ..Default::default()
    };
    let ok = unsafe { GetProcessMemoryInfo(GetCurrentProcess(), &mut c, size) };
    (ok != 0 && c.working_set > 0).then_some(c.working_set as u64)
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
pub fn resident_bytes() -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    status
        .lines()
        .find_map(|l| l.strip_prefix("VmRSS:"))?
        .split_whitespace()
        .next()?
        .parse::<u64>()
        .ok()?
        .checked_mul(1024)
}
