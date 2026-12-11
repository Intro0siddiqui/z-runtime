//! z-runtime: Cross-platform Zig event loop, monotonic timer queue, and OS runtime
//! for Zawra Browser (zero GLib dependency).

pub const clock = @import("clock.zig");
pub const timer = @import("timer.zig");
pub const loop = @import("loop.zig");
pub const c_abi = @import("c_abi.zig");

pub const Loop = loop.Loop;
pub const EventMask = loop.EventMask;
pub const ReadyEvent = loop.ReadyEvent;
pub const TimerQueue = timer.TimerQueue;
pub const TimerId = timer.TimerId;
pub const TimerCallback = timer.TimerCallback;

pub const nowNs = clock.nowNs;
pub const sleepNs = clock.sleepNs;

comptime {
    _ = c_abi;
}

test {
    _ = clock;
    _ = timer;
    _ = loop;
    _ = c_abi;
}
