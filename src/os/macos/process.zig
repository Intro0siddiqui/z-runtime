//! macOS/Darwin process identity, raw stdio, and exit-pipe polling implementation.

const std = @import("std");
const builtin = @import("builtin");
const types = @import("../../types.zig");

const darwin_pthread = if (builtin.os.tag.isDarwin()) struct {
    extern "c" fn pthread_threadid_np(thread: ?*anyopaque, thread_id: *u64) c_int;
} else struct {};

pub const Error = error{
    InvalidArgument,
    BadFileDescriptor,
    WriteFailed,
    InputOutput,
    EndOfStream,
    Unexpected,
};

/// Returns the current process ID.
pub fn pid() u32 {
    const p = std.c.getpid();
    return if (p < 0) 0 else @intCast(p);
}

/// Returns the current thread ID (`pthread_threadid_np` on Darwin, `std.Thread.getCurrentId()` on BSDs).
pub fn tid() u64 {
    if (comptime builtin.os.tag.isDarwin()) {
        var thread_id: u64 = 0;
        _ = darwin_pthread.pthread_threadid_np(null, &thread_id);
        return thread_id;
    }
    return @intCast(std.Thread.getCurrentId());
}

/// Formats the numeric UID into `buf` and returns the populated slice.
pub fn uidOrUserTag(buf: []u8) []const u8 {
    const uid = std.c.getuid();
    return std.fmt.bufPrint(buf, "{d}", .{uid}) catch buf[0..0];
}

fn writeFdAll(fd: i32, bytes: []const u8) Error!void {
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = std.c.write(fd, bytes.ptr + written, bytes.len - written);
        if (rc > 0) {
            written += @intCast(rc);
            continue;
        }
        if (rc == 0) return error.WriteFailed;
        if (std.c._errno().* == @intFromEnum(std.c.E.INTR)) continue;
        return error.WriteFailed;
    }
}

/// Writes all bytes directly to standard output (fd 1), looping on partial writes & `EINTR`.
pub fn writeStdout(bytes: []const u8) Error!void {
    try writeFdAll(1, bytes);
}

/// Writes all bytes directly to standard error (fd 2), looping on partial writes & `EINTR`.
pub fn writeStderr(bytes: []const u8) Error!void {
    try writeFdAll(2, bytes);
}

/// Polls a raw pipe file descriptor for readability up to `timeout_ms` and reads
/// available bytes into `buf`.
pub fn pollReadPipe(raw_handle: i64, buf: []u8, timeout_ms: i32) Error!types.PipePollResult {
    if (raw_handle < 0 or raw_handle > std.math.maxInt(i32)) return error.BadFileDescriptor;
    if (timeout_ms < 0) return error.InvalidArgument;
    if (buf.len == 0) return error.InvalidArgument;

    const fd: i32 = @intCast(raw_handle);
    var pfd = [1]std.c.pollfd{.{
        .fd = fd,
        .events = std.c.POLL.IN | std.c.POLL.HUP | std.c.POLL.ERR,
        .revents = 0,
    }};

    while (true) {
        const rc = std.c.poll(&pfd, 1, timeout_ms);
        if (rc == 0) return .{ .state = .pending, .bytes_read = 0 };
        if (rc > 0) break;
        const err_no = std.c._errno().*;
        if (err_no == @intFromEnum(std.c.E.INTR)) continue;
        if (err_no == @intFromEnum(std.c.E.BADF)) return error.BadFileDescriptor;
        if (err_no == @intFromEnum(std.c.E.INVAL)) return error.InvalidArgument;
        return error.Unexpected;
    }

    const revents = pfd[0].revents;
    if ((revents & std.c.POLL.NVAL) != 0) return error.BadFileDescriptor;

    if ((revents & std.c.POLL.IN) != 0) {
        while (true) {
            const n = std.c.read(fd, buf.ptr, buf.len);
            if (n > 0) return .{ .state = .ready, .bytes_read = @intCast(n) };
            if (n == 0) return .{ .state = .eof, .bytes_read = 0 };
            const err_no = std.c._errno().*;
            if (err_no == @intFromEnum(std.c.E.INTR)) continue;
            if (err_no == @intFromEnum(std.c.E.AGAIN)) return .{ .state = .pending, .bytes_read = 0 };
            if (err_no == @intFromEnum(std.c.E.BADF)) return error.BadFileDescriptor;
            if (err_no == @intFromEnum(std.c.E.IO)) return error.InputOutput;
            return error.Unexpected;
        }
    }

    if ((revents & std.c.POLL.HUP) != 0) {
        return .{ .state = .eof, .bytes_read = 0 };
    }
    if ((revents & std.c.POLL.ERR) != 0) {
        return error.InputOutput;
    }
    return .{ .state = .pending, .bytes_read = 0 };
}

/// Polls a supervisor exit-status pipe for a 4-byte POSIX `waitpid(2)` status word.
/// Returns `null` when pending, `error.EndOfStream` on EOF/short read, or the decoded `ExitStatus`.
pub fn pollChildExitPipe(raw_handle: i64, timeout_ms: i32) Error!?types.ExitStatus {
    if (raw_handle < 0 or raw_handle > std.math.maxInt(i32)) return error.BadFileDescriptor;
    if (timeout_ms < 0) return error.InvalidArgument;

    var raw_bytes: [4]u8 = undefined;
    const first = try pollReadPipe(raw_handle, &raw_bytes, timeout_ms);
    switch (first.state) {
        .pending => return null,
        .eof => return error.EndOfStream,
        .ready => {},
    }

    var total: usize = first.bytes_read;
    const follow_timeout: i32 = if (timeout_ms > 0) timeout_ms else 50;
    while (total < raw_bytes.len) {
        const next = try pollReadPipe(raw_handle, raw_bytes[total..], follow_timeout);
        switch (next.state) {
            .ready => total += next.bytes_read,
            .eof, .pending => return error.EndOfStream,
        }
    }

    const wstatus: i32 = @bitCast(raw_bytes);
    return types.ExitStatus.decodePosixWaitStatus(wstatus);
}
