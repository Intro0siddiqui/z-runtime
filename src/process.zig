//! OS-agnostic process identity & raw stdio contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/process.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/process.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/process.zig"),
    .windows => @import("os/windows/process.zig"),
    else => @compileError("z-runtime/process: unsupported target OS"),
};

comptime {
    safety.verifyBackend("process", os_impl, &.{
        "pid",
        "tid",
        "uidOrUserTag",
        "writeStdout",
        "writeStderr",
    });
}

/// Returns the current process ID.
pub fn pid() u32 {
    return os_impl.pid();
}

/// Returns the current thread ID.
pub fn tid() u64 {
    return os_impl.tid();
}

/// Writes a stable per-user identifier (numeric UID on POSIX, username on Windows)
/// into `buf` and returns the populated slice.
pub fn uidOrUserTag(buf: []u8) []const u8 {
    return os_impl.uidOrUserTag(buf);
}

/// Writes all bytes directly to standard output without buffering.
pub fn writeStdout(bytes: []const u8) !void {
    return os_impl.writeStdout(bytes);
}

/// Writes all bytes directly to standard error without buffering.
pub fn writeStderr(bytes: []const u8) !void {
    return os_impl.writeStderr(bytes);
}
