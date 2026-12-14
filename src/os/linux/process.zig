//! Linux process identity, raw unbuffered stdio, and exit-pipe polling backend.

const std = @import("std");
const linux = std.os.linux;
const types = @import("../../types.zig");
const time = @import("../../time.zig");

pub const Error = error{
    InvalidArgument,
    BrokenPipe,
    AccessDenied,
    BadFileDescriptor,
    InputOutput,
    NoSpaceLeft,
    EndOfStream,
    TimedOut,
    Unexpected,
};

/// Returns the current process ID.
pub fn pid() u32 {
    return @intCast(linux.getpid());
}

/// Returns the current thread ID.
pub fn tid() u64 {
    return @intCast(linux.gettid());
}

/// Formats the current numeric UID into `buf` and returns the populated slice.
pub fn uidOrUserTag(buf: []u8) []const u8 {
    const uid: u32 = linux.getuid();
    return std.fmt.bufPrint(buf, "{d}", .{uid}) catch buf[0..0];
}

fn writeAllFd(fd: i32, bytes: []const u8) Error!void {
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = linux.write(fd, bytes[written..].ptr, bytes.len - written);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return error.Unexpected;
                written += rc;
            },
            .INTR => continue,
            .PIPE => return error.BrokenPipe,
            .ACCES, .PERM => return error.AccessDenied,
            .BADF => return error.BadFileDescriptor,
            .IO => return error.InputOutput,
            .NOSPC => return error.NoSpaceLeft,
            else => return error.Unexpected,
        }
    }
}

/// Writes all bytes directly to stdout (fd 1), looping on partial writes and `EINTR`.
pub fn writeStdout(bytes: []const u8) Error!void {
    return writeAllFd(1, bytes);
}

/// Writes all bytes directly to stderr (fd 2), looping on partial writes and `EINTR`.
pub fn writeStderr(bytes: []const u8) Error!void {
    return writeAllFd(2, bytes);
}

/// Polls a raw pipe file descriptor for readability up to `timeout_ms` and reads
/// available bytes into `buf`.
pub fn pollReadPipe(raw_handle: i64, buf: []u8, timeout_ms: i32) Error!types.PipePollResult {
    if (raw_handle < 0 or raw_handle > std.math.maxInt(i32)) return error.BadFileDescriptor;
    if (timeout_ms < 0) return error.InvalidArgument;
    if (buf.len == 0) return error.InvalidArgument;

    const fd: i32 = @intCast(raw_handle);
    var pfd = [1]linux.pollfd{.{
        .fd = fd,
        .events = linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR,
        .revents = 0,
    }};

    const start_ns = if (timeout_ms > 0) time.monotonicNs() else 0;
    const deadline_ns = if (timeout_ms > 0)
        start_ns +| (@as(u64, @intCast(timeout_ms)) * std.time.ns_per_ms)
    else
        0;

    while (true) {
        const poll_timeout: i32 = if (timeout_ms == 0) 0 else blk: {
            const now = time.monotonicNs();
            if (now >= deadline_ns) return .{ .state = .pending, .bytes_read = 0 };
            const rem_ns = deadline_ns - now;
            const rem_ms = (rem_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
            break :blk @intCast(@min(rem_ms, @as(u64, std.math.maxInt(i32))));
        };

        const rc = linux.poll(&pfd, 1, poll_timeout);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return .{ .state = .pending, .bytes_read = 0 };
                break;
            },
            .INTR => continue,
            .BADF => return error.BadFileDescriptor,
            .INVAL => return error.InvalidArgument,
            else => return error.Unexpected,
        }
    }

    const revents = pfd[0].revents;
    if ((revents & linux.POLL.NVAL) != 0) return error.BadFileDescriptor;

    if ((revents & linux.POLL.IN) != 0) {
        while (true) {
            const n = linux.read(fd, buf.ptr, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) return .{ .state = .eof, .bytes_read = 0 };
                    return .{ .state = .ready, .bytes_read = n };
                },
                .INTR => continue,
                .AGAIN => return .{ .state = .pending, .bytes_read = 0 },
                .BADF => return error.BadFileDescriptor,
                .IO => return error.InputOutput,
                else => return error.Unexpected,
            }
        }
    }

    if ((revents & linux.POLL.HUP) != 0) {
        return .{ .state = .eof, .bytes_read = 0 };
    }
    if ((revents & linux.POLL.ERR) != 0) {
        return error.InputOutput;
    }
    return .{ .state = .pending, .bytes_read = 0 };
}

/// Polls a supervisor exit-status pipe for a 4-byte POSIX `waitpid(2)` status word.
/// Returns `null` when pending, `error.EndOfStream` on EOF, `error.TimedOut` on partial
/// read timeout, or the decoded `ExitStatus`.
pub fn pollChildExitPipe(raw_handle: i64, timeout_ms: i32) Error!?types.ExitStatus {
    if (raw_handle < 0 or raw_handle > std.math.maxInt(i32)) return error.BadFileDescriptor;
    if (timeout_ms < 0) return error.InvalidArgument;

    const start_ns = time.monotonicNs();
    const deadline_ns = start_ns +| (@as(u64, @intCast(timeout_ms)) * std.time.ns_per_ms);

    var raw_bytes: [4]u8 = undefined;
    var got: usize = 0;

    while (got < raw_bytes.len) {
        const remaining_ms: i32 = if (timeout_ms == 0) 0 else blk: {
            const now = time.monotonicNs();
            if (now >= deadline_ns) break :blk 0;
            const rem_ns = deadline_ns - now;
            const rem_ms = (rem_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
            break :blk @intCast(@min(rem_ms, @as(u64, std.math.maxInt(i32))));
        };

        const res = try pollReadPipe(raw_handle, raw_bytes[got..], remaining_ms);
        switch (res.state) {
            .ready => got += res.bytes_read,
            .eof => return error.EndOfStream,
            .pending => {
                if (got == 0) return null;
                return error.TimedOut;
            },
        }
    }

    const wstatus: i32 = @bitCast(raw_bytes);
    return types.ExitStatus.decodePosixWaitStatus(wstatus);
}
