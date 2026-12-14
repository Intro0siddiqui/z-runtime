//! Linux async-signal-safe crash handler backend (`sigaction` + raw syscalls).

const std = @import("std");
const linux = std.os.linux;
const safety = @import("../../safety.zig");

var crash_log_path: safety.BoundedBuf(512) = safety.BoundedBuf(512).init();
var install_claimed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);
var handler_installed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

pub const Error = error{
    InvalidPath,
    PathTooLong,
    SignalInstallFailed,
};

fn appendUnsigned(buf: *safety.BoundedBuf(128), val: u32) void {
    var digits: [16]u8 = undefined;
    var n: usize = 0;
    var v: u32 = val;
    if (v == 0) {
        buf.appendByte('0') catch {};
        return;
    }
    while (v > 0 and n < digits.len) : (n += 1) {
        digits[n] = @intCast('0' + (v % 10));
        v /= 10;
    }
    while (n > 0) {
        n -= 1;
        buf.appendByte(digits[n]) catch {};
    }
}

fn writeAllRaw(fd: i32, bytes: []const u8) void {
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = linux.write(fd, bytes[written..].ptr, bytes.len - written);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return;
                written += rc;
            },
            .INTR => continue,
            else => return,
        }
    }
}

fn crashHandler(sig: linux.SIG) callconv(.c) void {
    if (crash_log_path.len > 0) {
        const flags: linux.O = .{
            .ACCMODE = .WRONLY,
            .CREAT = true,
            .APPEND = true,
            .CLOEXEC = true,
        };
        const open_rc = linux.openat(linux.AT.FDCWD, crash_log_path.sliceZ().ptr, flags, 0o600);
        if (linux.errno(open_rc) == .SUCCESS) {
            const fd: i32 = @intCast(open_rc);
            var msg = safety.BoundedBuf(128).init();
            msg.appendSlice("z-runtime crash: signal=") catch {};
            appendUnsigned(&msg, @intCast(@intFromEnum(sig)));
            msg.appendSlice(" pid=") catch {};
            appendUnsigned(&msg, @intCast(linux.getpid()));
            msg.appendByte('\n') catch {};
            writeAllRaw(fd, msg.slice());
            _ = linux.close(fd);
        }
    }

    // SA.RESETHAND restored the default disposition; re-raise to terminate cleanly.
    _ = linux.tgkill(linux.getpid(), linux.gettid(), sig);
}

/// Installs an async-signal-safe crash handler with `SA.RESETHAND` for
/// `SIGSEGV`, `SIGABRT`, `SIGBUS`, `SIGFPE`, and `SIGILL`.
pub fn installCrashHandler(log_path: []const u8) Error!void {
    const next_path = safety.BoundedBuf(512).fromCStrSlice(log_path) catch |err| switch (err) {
        error.InvalidInput => return error.InvalidPath,
        error.BufferOverflow => return error.PathTooLong,
    };

    if (install_claimed.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        return;
    }
    errdefer install_claimed.store(false, .release);

    crash_log_path = next_path;

    const act: linux.Sigaction = .{
        .handler = .{ .handler = crashHandler },
        .mask = linux.sigemptyset(),
        .flags = linux.SA.RESETHAND,
    };

    const crash_signals = [_]linux.SIG{
        .SEGV,
        .ABRT,
        .BUS,
        .FPE,
        .ILL,
    };

    for (crash_signals) |sig| {
        const rc = linux.sigaction(sig, &act, null);
        if (linux.errno(rc) != .SUCCESS) {
            return error.SignalInstallFailed;
        }
    }

    handler_installed.store(true, .release);
}

/// Returns `true` if `installCrashHandler` has succeeded in this process.
pub fn isCrashHandlerInstalled() bool {
    return handler_installed.load(.acquire);
}
