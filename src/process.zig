//! OS-agnostic process identity, raw stdio, and exit-pipe polling contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/process.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");
const types = @import("types.zig");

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
        "pollReadPipe",
        "pollChildExitPipe",
        "spawnDetached",
        "openUri",
    });
    safety.verifyModule("process", @This());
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

/// Polls a raw OS pipe handle for readability up to `timeout_ms` and reads
/// available bytes into `buf`.
pub fn pollReadPipe(raw_handle: i64, buf: []u8, timeout_ms: i32) !types.PipePollResult {
    return os_impl.pollReadPipe(raw_handle, buf, timeout_ms);
}

/// Polls a supervisor exit-status pipe for a 4-byte exit word, returning `null`
/// when pending, `error.EndOfStream` on EOF/short read, or the decoded `ExitStatus`.
pub fn pollChildExitPipe(raw_handle: i64, timeout_ms: i32) !?types.ExitStatus {
    return os_impl.pollChildExitPipe(raw_handle, timeout_ms);
}

/// Validates a URI for `openUri`: non-empty and free of ASCII control bytes
/// (`< 0x20`, including NUL) and DEL (`0x7f`).
pub fn validateUri(uri: []const u8) error{InvalidUri}!void {
    if (uri.len == 0) return error.InvalidUri;
    for (uri) |b| {
        if (b < 0x20 or b == 0x7f) return error.InvalidUri;
    }
}

/// Spawns `argv` detached from the caller's session and stdio without leaving
/// zombie processes behind.
pub fn spawnDetached(argv: []const [:0]const u8) !void {
    return os_impl.spawnDetached(argv);
}

/// Opens `uri` with the operating system's default handler (detached).
/// Rejects empty URIs and URIs containing ASCII control bytes (`< 0x20` or `0x7f`).
pub fn openUri(uri: []const u8) !void {
    try validateUri(uri);
    return os_impl.openUri(uri);
}

test "process: openUri rejects empty and control-byte URIs" {
    const std = @import("std");
    try std.testing.expectError(error.InvalidUri, openUri(""));
    try std.testing.expectError(error.InvalidUri, openUri("https://example.com\x00"));
    try std.testing.expectError(error.InvalidUri, openUri("https://example.com\n"));
    try std.testing.expectError(error.InvalidUri, openUri("https://example.com\r\n"));
    try std.testing.expectError(error.InvalidUri, openUri("https://example.com\t"));
    try std.testing.expectError(error.InvalidUri, openUri("\x1fhttps://example.com"));
    try std.testing.expectError(error.InvalidUri, openUri("https://example.com\x7f"));

    try validateUri("https://example.com/path?a=1&b=2#frag");
    try validateUri("mailto:user@example.com");
}

test "process: spawnDetached rejects empty argv" {
    const std = @import("std");
    const empty: []const [:0]const u8 = &.{};
    try std.testing.expectError(error.InvalidArgument, spawnDetached(empty));
    try std.testing.expectError(error.InvalidArgument, spawnDetached(&.{""}));
}
