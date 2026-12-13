//! Windows time backend: QPC monotonic clock, FILETIME wall clock, and Sleep.

const std = @import("std");

const FILETIME = extern struct {
    dwLowDateTime: u32,
    dwHighDateTime: u32,
};

extern "kernel32" fn QueryPerformanceFrequency(lpFrequency: *i64) callconv(.winapi) c_int;
extern "kernel32" fn QueryPerformanceCounter(lpPerformanceCount: *i64) callconv(.winapi) c_int;
extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *FILETIME) callconv(.winapi) void;
extern "kernel32" fn Sleep(dwMilliseconds: u32) callconv(.winapi) void;

/// Windows FILETIME epoch (1601-01-01) to Unix epoch (1970-01-01) in 100ns ticks.
const WINDOWS_TO_UNIX_EPOCH_100NS: u64 = 116_444_736_000_000_000;
const TICKS_PER_SEC: u64 = 10_000_000;
const NS_PER_SEC: u128 = 1_000_000_000;
const NS_PER_MS: u64 = 1_000_000;
/// Maximum finite milliseconds accepted by Win32 `Sleep` (0xFFFFFFFF is INFINITE).
const MAX_SLEEP_MS: u64 = 0xFFFF_FFFE;

/// Returns a monotonic timestamp in nanoseconds using QPC with overflow-safe u128 scaling.
pub fn monotonicNs() u64 {
    var freq: i64 = 0;
    var counter: i64 = 0;
    if (QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return 0;
    if (QueryPerformanceCounter(&counter) == 0 or counter <= 0) return 0;

    const scaled: u128 = (@as(u128, @intCast(counter)) * NS_PER_SEC) / @as(u128, @intCast(freq));
    if (scaled > std.math.maxInt(u64)) return std.math.maxInt(u64);
    return @intCast(scaled);
}

/// Returns current wall-clock Unix epoch time in seconds via `GetSystemTimeAsFileTime`.
pub fn realtimeSecs() u64 {
    var ft: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
    GetSystemTimeAsFileTime(&ft);
    const ticks: u64 = (@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime);
    if (ticks <= WINDOWS_TO_UNIX_EPOCH_100NS) return 0;
    return (ticks - WINDOWS_TO_UNIX_EPOCH_100NS) / TICKS_PER_SEC;
}

/// Sleeps the current thread for at least `ns` nanoseconds (rounding up, min 1ms for `ns > 0`).
pub fn sleepNs(ns: u64) void {
    if (ns == 0) return;
    const whole_ms = ns / NS_PER_MS;
    const rem_ns = ns % NS_PER_MS;
    const rounded_ms: u64 = whole_ms + @as(u64, @intFromBool(rem_ns != 0));
    const clamped_ms: u32 = @intCast(@min(@max(rounded_ms, 1), MAX_SLEEP_MS));
    Sleep(clamped_ms);
}
