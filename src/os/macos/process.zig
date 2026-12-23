//! macOS/Darwin process identity, raw stdio, and exit-pipe polling implementation.

const std = @import("std");
const builtin = @import("builtin");
const types = @import("../../types.zig");
const time = @import("../../time.zig");

const darwin_pthread = if (builtin.os.tag.isDarwin()) struct {
    extern "c" fn pthread_threadid_np(thread: ?*anyopaque, thread_id: *u64) c_int;
} else struct {};

pub const Error = error{
    InvalidArgument,
    InvalidUri,
    UriTooLong,
    BadFileDescriptor,
    WriteFailed,
    InputOutput,
    EndOfStream,
    TimedOut,
    ForkFailed,
    ExecFailed,
    OpenFailed,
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
        if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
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

        const rc = std.c.poll(&pfd, 1, poll_timeout);
        if (rc == 0) return .{ .state = .pending, .bytes_read = 0 };
        if (rc > 0) break;
        const err_no = std.c._errno().*;
        if (err_no == @backingInt(std.c.E.INTR)) continue;
        if (err_no == @backingInt(std.c.E.BADF)) return error.BadFileDescriptor;
        if (err_no == @backingInt(std.c.E.INVAL)) return error.InvalidArgument;
        return error.Unexpected;
    }

    const revents = pfd[0].revents;
    if ((revents & std.c.POLL.NVAL) != 0) return error.BadFileDescriptor;

    // On macOS, poll(2) may set POLLHUP without POLLIN while buffered bytes remain.
    // Enter read(2) on either POLLIN or POLLHUP to drain buffered data before reporting .eof.
    if ((revents & (std.c.POLL.IN | std.c.POLL.HUP)) != 0) {
        while (true) {
            const n = std.c.read(fd, buf.ptr, buf.len);
            if (n > 0) return .{ .state = .ready, .bytes_read = @intCast(n) };
            if (n == 0) return .{ .state = .eof, .bytes_read = 0 };
            const err_no = std.c._errno().*;
            if (err_no == @backingInt(std.c.E.INTR)) continue;
            if (err_no == @backingInt(std.c.E.AGAIN)) {
                if ((revents & std.c.POLL.HUP) != 0) return .{ .state = .eof, .bytes_read = 0 };
                return .{ .state = .pending, .bytes_read = 0 };
            }
            if (err_no == @backingInt(std.c.E.BADF)) return error.BadFileDescriptor;
            if (err_no == @backingInt(std.c.E.IO)) return error.InputOutput;
            return error.Unexpected;
        }
    }

    if ((revents & std.c.POLL.ERR) != 0) {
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

const max_detached_argv: usize = 64;
const max_uri_len: usize = 4096;

extern "c" fn fork() i32;
extern "c" fn setsid() i32;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn waitpid(child_pid: i32, status: ?*c_int, options: c_int) i32;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;

const c_o_rdwr: c_int = 2;

fn redirectStdioToDevNull() void {
    const devnull = open("/dev/null", c_o_rdwr);
    if (devnull < 0) return;
    _ = dup2(devnull, 0);
    _ = dup2(devnull, 1);
    _ = dup2(devnull, 2);
    if (devnull > 2) _ = close(devnull);
}

/// Spawns `argv` detached via double-fork + `setsid` + `execvp`.
/// Reaps the intermediate child immediately with `waitpid` so zero zombies remain.
pub fn spawnDetached(argv: []const [:0]const u8) Error!void {
    if (argv.len == 0 or argv.len > max_detached_argv) return error.InvalidArgument;
    if (argv[0].len == 0) return error.InvalidArgument;

    var c_argv: [max_detached_argv + 1]?[*:0]const u8 = @splat(null);
    for (argv, 0..) |arg, i| {
        c_argv[i] = arg.ptr;
    }

    const first_pid = fork();
    if (first_pid < 0) return error.ForkFailed;

    if (first_pid == 0) {
        _ = setsid();
        const second_pid = fork();
        if (second_pid < 0) _exit(126);
        if (second_pid > 0) _exit(0);

        redirectStdioToDevNull();
        _ = execvp(c_argv[0].?, @ptrCast(&c_argv));
        _exit(127);
    }

    var status: c_int = 0;
    while (true) {
        const waited = waitpid(first_pid, &status, 0);
        if (waited >= 0) break;
        if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
        return error.Unexpected;
    }

    const decoded = types.ExitStatus.decodePosixWaitStatus(@as(i32, status));
    if (decoded.kind != .exited or decoded.code != 0) {
        return error.ForkFailed;
    }
}

/// Opens `uri` detached via macOS `open`.
pub fn openUri(uri: []const u8) Error!void {
    if (uri.len == 0) return error.InvalidUri;
    for (uri) |b| {
        if (b < 0x20 or b == 0x7f) return error.InvalidUri;
    }
    if (uri.len > max_uri_len) return error.UriTooLong;

    var uri_buf: [max_uri_len + 1]u8 = undefined;
    @memcpy(uri_buf[0..uri.len], uri);
    uri_buf[uri.len] = 0;
    const uri_z: [:0]const u8 = uri_buf[0..uri.len :0];

    return spawnDetached(&.{ "open", uri_z });
}
