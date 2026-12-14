//! macOS/Darwin async-signal-safe crash handler implementation.

const std = @import("std");
const safety = @import("../../safety.zig");

var crash_log_path: safety.BoundedBuf(512) = safety.BoundedBuf(512).init();
var install_claimed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);
var handler_installed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

fn signalName(sig: std.c.SIG) []const u8 {
    return switch (sig) {
        .SEGV => "SIGSEGV",
        .ABRT => "SIGABRT",
        .BUS => "SIGBUS",
        .FPE => "SIGFPE",
        .ILL => "SIGILL",
        else => "UNKNOWN",
    };
}

fn writeRawAll(fd: i32, bytes: []const u8) void {
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = std.c.write(fd, bytes.ptr + written, bytes.len - written);
        if (rc <= 0) break;
        written += @intCast(rc);
    }
}

fn crashSignalHandler(sig: std.c.SIG) callconv(.c) void {
    if (crash_log_path.len > 0) {
        const flags: std.c.O = .{
            .ACCMODE = .WRONLY,
            .CREAT = true,
            .APPEND = true,
            .CLOEXEC = true,
        };
        const fd = std.c.open(crash_log_path.sliceZ().ptr, flags, @as(c_uint, 0o600));
        if (fd >= 0) {
            var msg = safety.BoundedBuf(128).init();
            msg.appendSlice("z-runtime crash: fatal signal ") catch {};
            msg.appendSlice(signalName(sig)) catch {};
            msg.appendSlice("\n") catch {};
            writeRawAll(fd, msg.slice());
            _ = std.c.close(fd);
        }
    }
    _ = std.c.raise(sig);
}

/// Installs an async-signal-safe crash handler with `SA.RESETHAND` for
/// `SIGSEGV`, `SIGABRT`, `SIGBUS`, `SIGFPE`, and `SIGILL`.
pub fn installCrashHandler(log_path: []const u8) !void {
    const next_path = safety.BoundedBuf(512).fromCStrSlice(log_path) catch |err| switch (err) {
        error.InvalidInput => return error.InvalidPath,
        error.BufferOverflow => return error.PathTooLong,
    };

    if (install_claimed.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        return;
    }
    errdefer install_claimed.store(false, .release);

    crash_log_path = next_path;

    var mask: std.c.sigset_t = 0;
    _ = std.c.sigemptyset(&mask);

    const sa = std.c.Sigaction{
        .handler = .{ .handler = crashSignalHandler },
        .mask = mask,
        .flags = std.c.SA.RESETHAND,
    };

    const signals = [_]std.c.SIG{
        std.c.SIG.SEGV,
        std.c.SIG.ABRT,
        std.c.SIG.BUS,
        std.c.SIG.FPE,
        std.c.SIG.ILL,
    };

    for (signals) |sig| {
        if (std.c.sigaction(sig, &sa, null) != 0) {
            return error.SignalInstallFailed;
        }
    }

    handler_installed.store(true, .release);
}

/// Returns `true` if `installCrashHandler` has succeeded in this process.
pub fn isCrashHandlerInstalled() bool {
    return handler_installed.load(.acquire);
}
