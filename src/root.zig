//! z-runtime: Cross-platform Zig OS runtime, event loop, monotonic timer queue,
//! and comptime memory-safety verification layer for Zawra Browser (zero GLib).

pub const safety = @import("safety.zig");
pub const types = @import("types.zig");

// Core event loop, timer queue, and C ABI (preserved for backwards compatibility).
pub const clock = @import("clock.zig");
pub const timer = @import("timer.zig");
pub const loop = @import("loop.zig");
pub const c_abi = @import("c_abi.zig");

// Cross-platform OS runtime subsystems (comptime-dispatched to src/os/{linux,macos,windows}/).
pub const time = @import("time.zig");
pub const fs = @import("fs.zig");
pub const dynlib = @import("dynlib.zig");
pub const dirs = @import("dirs.zig");
pub const env = @import("env.zig");
pub const process = @import("process.zig");
pub const signal = @import("signal.zig");
pub const log = @import("log.zig");
pub const mem = @import("mem.zig");
pub const input = @import("input.zig");
pub const font_cache = @import("font_cache.zig");
pub const dialog = @import("dialog.zig");

// Convenience re-exports.
pub const Loop = loop.Loop;
pub const EventMask = loop.EventMask;
pub const ReadyEvent = loop.ReadyEvent;
pub const TimerQueue = timer.TimerQueue;
pub const TimerId = timer.TimerId;
pub const TimerCallback = timer.TimerCallback;

pub const FileStat = types.FileStat;
pub const Protection = types.Protection;
pub const KeyCode = types.KeyCode;
pub const DirEntry = types.DirEntry;
pub const DirEntryKind = types.DirEntryKind;
pub const LogLevel = types.LogLevel;
pub const ExitKind = types.ExitKind;
pub const ExitStatus = types.ExitStatus;
pub const PipePollState = types.PipePollState;
pub const PipePollResult = types.PipePollResult;

pub const nowNs = clock.nowNs;
pub const sleepNs = clock.sleepNs;

// Comptime memory-safety & ABI verification across the entire public surface.
comptime {
    _ = c_abi;
    safety.verifyModule("safety", safety);
    safety.verifyModule("types", types);
    safety.verifyModule("clock", clock);
    safety.verifyModule("timer", timer);
    safety.verifyModule("loop", loop);
    safety.verifyModule("c_abi", c_abi);
    safety.verifyModule("time", time);
    safety.verifyModule("fs", fs);
    safety.verifyModule("dynlib", dynlib);
    safety.verifyModule("dirs", dirs);
    safety.verifyModule("env", env);
    safety.verifyModule("process", process);
    safety.verifyModule("signal", signal);
    safety.verifyModule("log", log);
    safety.verifyModule("mem", mem);
    safety.verifyModule("input", input);
    safety.verifyModule("font_cache", font_cache);
    safety.verifyModule("dialog", dialog);
    safety.assertPod(EventMask);
    safety.assertFfiSize(EventMask, 4);
    safety.assertPod(ReadyEvent);
    safety.assertFfiSize(ReadyEvent, 16);
}

test {
    _ = safety;
    _ = types;
    _ = clock;
    _ = timer;
    _ = loop;
    _ = c_abi;
    _ = time;
    _ = fs;
    _ = dynlib;
    _ = dirs;
    _ = env;
    _ = process;
    _ = signal;
    _ = log;
    _ = mem;
    _ = input;
    _ = font_cache;
    _ = dialog;
}
