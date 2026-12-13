//! macOS/Darwin monotonic & realtime clock and sleep implementation.

const std = @import("std");

/// Returns a monotonic timestamp in nanoseconds (never jumps backward).
pub fn monotonicNs() u64 {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts) != 0) return 0;
    if (ts.sec < 0 or ts.nsec < 0) return 0;
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

/// Returns current wall-clock Unix epoch time in seconds.
pub fn realtimeSecs() u64 {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(std.c.CLOCK.REALTIME, &ts) != 0) return 0;
    if (ts.sec < 0) return 0;
    return @intCast(ts.sec);
}

/// Sleeps the current thread for `ns` nanoseconds (retrying on EINTR).
pub fn sleepNs(ns: u64) void {
    if (ns == 0) return;
    var req = std.c.timespec{
        .sec = @intCast(ns / std.time.ns_per_s),
        .nsec = @intCast(ns % std.time.ns_per_s),
    };
    var rem: std.c.timespec = undefined;
    while (std.c.nanosleep(&req, &rem) != 0) {
        if (std.c._errno().* == @intFromEnum(std.c.E.INTR)) {
            req = rem;
            continue;
        }
        break;
    }
}
