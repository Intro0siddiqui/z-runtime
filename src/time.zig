//! OS-agnostic monotonic & realtime clock and sleep interface.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/time.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/time.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/time.zig"),
    .windows => @import("os/windows/time.zig"),
    else => @compileError("z-runtime/time: unsupported target OS"),
};

comptime {
    safety.verifyBackend("time", os_impl, &.{
        "monotonicNs",
        "realtimeSecs",
        "sleepNs",
    });
}

/// Returns a monotonic timestamp in nanoseconds (never jumps backward).
pub fn monotonicNs() u64 {
    return os_impl.monotonicNs();
}

/// Returns current wall-clock Unix epoch time in seconds.
pub fn realtimeSecs() u64 {
    return os_impl.realtimeSecs();
}

/// Sleeps the current thread for `ns` nanoseconds (best-effort).
pub fn sleepNs(ns: u64) void {
    if (ns == 0) return;
    os_impl.sleepNs(ns);
}

test "time monotonic and realtime" {
    const t0 = monotonicNs();
    sleepNs(1 * std.time.ns_per_ms);
    const t1 = monotonicNs();
    try std.testing.expect(t1 >= t0);
    try std.testing.expect(t1 - t0 >= 400_000);
    // Realtime epoch should be > 2020-01-01 (1577836800)
    try std.testing.expect(realtimeSecs() > 1_577_836_800);
}
