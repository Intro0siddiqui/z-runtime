//! Linux process identity & raw unbuffered stdio backend.

const std = @import("std");
const linux = std.os.linux;

pub const Error = error{
    BrokenPipe,
    AccessDenied,
    BadFileDescriptor,
    InputOutput,
    NoSpaceLeft,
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
