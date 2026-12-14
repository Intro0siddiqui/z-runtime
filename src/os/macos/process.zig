//! macOS/Darwin process identity & raw stdio implementation.

const std = @import("std");
const builtin = @import("builtin");

const darwin_pthread = if (builtin.os.tag.isDarwin()) struct {
    extern "c" fn pthread_threadid_np(thread: ?*anyopaque, thread_id: *u64) c_int;
} else struct {};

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

fn writeFdAll(fd: i32, bytes: []const u8) !void {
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
pub fn writeStdout(bytes: []const u8) !void {
    try writeFdAll(1, bytes);
}

/// Writes all bytes directly to standard error (fd 2), looping on partial writes & `EINTR`.
pub fn writeStderr(bytes: []const u8) !void {
    try writeFdAll(2, bytes);
}
