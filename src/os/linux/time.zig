//! Linux monotonic/realtime clock and nanosleep backend.

const std = @import("std");
const linux = std.os.linux;

/// Returns a monotonic timestamp in nanoseconds (never jumps backward).
pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    const rc = linux.clock_gettime(.MONOTONIC, &ts);
    if (linux.errno(rc) != .SUCCESS or ts.sec < 0 or ts.nsec < 0) return 0;
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

/// Returns current wall-clock Unix epoch time in seconds.
pub fn realtimeSecs() u64 {
    var ts: linux.timespec = undefined;
    const rc = linux.clock_gettime(.REALTIME, &ts);
    if (linux.errno(rc) != .SUCCESS or ts.sec < 0) return 0;
    return @intCast(ts.sec);
}

/// Sleeps the current thread for `ns` nanoseconds, retrying on `EINTR`.
pub fn sleepNs(ns: u64) void {
    if (ns == 0) return;
    var req = linux.timespec{
        .sec = @intCast(ns / std.time.ns_per_s),
        .nsec = @intCast(ns % std.time.ns_per_s),
    };
    var rem: linux.timespec = undefined;
    while (true) {
        const rc = linux.nanosleep(&req, &rem);
        switch (linux.errno(rc)) {
            .SUCCESS => return,
            .INTR => req = rem,
            else => return,
        }
    }
}
