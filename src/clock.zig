const std = @import("std");
const builtin = @import("builtin");

extern "kernel32" fn QueryPerformanceFrequency(lpFrequency: *i64) callconv(.winapi) c_int;
extern "kernel32" fn QueryPerformanceCounter(lpPerformanceCount: *i64) callconv(.winapi) c_int;
extern "kernel32" fn Sleep(dwMilliseconds: u32) callconv(.winapi) void;

/// Returns a monotonic timestamp in nanoseconds suitable for frame pacing,
/// timer deadlines, and elapsed-time measurement.
pub fn nowNs() u64 {
    switch (builtin.os.tag) {
        .linux => {
            var ts: std.os.linux.timespec = undefined;
            const rc = std.os.linux.clock_gettime(.MONOTONIC, &ts);
            if (std.os.linux.errno(rc) != .SUCCESS) return 0;
            return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
        },
        .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => {
            var ts: std.c.timespec = undefined;
            if (std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts) != 0) return 0;
            return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
        },
        .windows => {
            var freq_raw: i64 = 0;
            if (QueryPerformanceFrequency(&freq_raw) == 0 or freq_raw <= 0) return 0;
            var counter_raw: i64 = 0;
            if (QueryPerformanceCounter(&counter_raw) == 0 or counter_raw < 0) return 0;
            const freq: u64 = @intCast(freq_raw);
            const counter: u64 = @intCast(counter_raw);
            const full: u128 = @as(u128, counter) * @as(u128, std.time.ns_per_s);
            return @intCast(full / freq);
        },
        else => return 0,
    }
}

/// Sleeps the current thread for `ns` nanoseconds (best-effort).
pub fn sleepNs(ns: u64) void {
    if (ns == 0) return;
    switch (builtin.os.tag) {
        .linux => {
            const req = std.os.linux.timespec{
                .sec = @intCast(ns / std.time.ns_per_s),
                .nsec = @intCast(ns % std.time.ns_per_s),
            };
            _ = std.os.linux.nanosleep(&req, null);
        },
        .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => {
            const req = std.c.timespec{
                .sec = @intCast(ns / std.time.ns_per_s),
                .nsec = @intCast(ns % std.time.ns_per_s),
            };
            _ = std.c.nanosleep(&req, null);
        },
        .windows => {
            const ms_u64 = @max(1, (ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms);
            const ms: u32 = @intCast(@min(ms_u64, std.math.maxInt(u32)));
            Sleep(ms);
        },
        else => {},
    }
}

test "clock is monotonic" {
    const t0 = nowNs();
    sleepNs(1 * std.time.ns_per_ms);
    const t1 = nowNs();
    try std.testing.expect(t1 >= t0);
    try std.testing.expect(t1 - t0 >= 500_000); // at least 0.5ms
}
