//! OS-agnostic standard directories & path resolution contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/dirs.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/dirs.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/dirs.zig"),
    .windows => @import("os/windows/dirs.zig"),
    else => @compileError("z-runtime/dirs: unsupported target OS"),
};

comptime {
    safety.verifyBackend("dirs", os_impl, &.{
        "profileDir",
        "cacheDir",
        "dataDir",
        "downloadsDir",
        "tempDir",
        "currentDir",
    });
}

pub const path_sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';

/// Returns the user profile/config directory for `app_name` (caller owns memory).
pub fn profileDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return os_impl.profileDir(allocator, app_name);
}

/// Returns the cache directory for `app_name` (caller owns memory).
pub fn cacheDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return os_impl.cacheDir(allocator, app_name);
}

/// Returns the persistent application data directory for `app_name` (caller owns memory).
pub fn dataDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return os_impl.dataDir(allocator, app_name);
}

/// Returns the user's Downloads directory (caller owns memory).
pub fn downloadsDir(allocator: std.mem.Allocator) ![]u8 {
    return os_impl.downloadsDir(allocator);
}

/// Returns the system temporary directory (caller owns memory).
pub fn tempDir(allocator: std.mem.Allocator) ![]u8 {
    return os_impl.tempDir(allocator);
}

/// Returns the current working directory (caller owns memory).
pub fn currentDir(allocator: std.mem.Allocator) ![]u8 {
    return os_impl.currentDir(allocator);
}

/// Returns a standard crash log file path inside `cacheDir(app_name)` (caller owns memory).
pub fn crashLogPath(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    const cache = try cacheDir(allocator, app_name);
    defer allocator.free(cache);
    return join2(allocator, cache, "crash.log");
}

/// Joins two path components with the native path separator.
pub fn join2(allocator: std.mem.Allocator, a: []const u8, b: []const u8) ![]u8 {
    if (a.len == 0) return allocator.dupe(u8, b);
    if (b.len == 0) return allocator.dupe(u8, a);
    const has_sep = a[a.len - 1] == '/' or a[a.len - 1] == '\\';
    if (has_sep) {
        return std.mem.concat(allocator, u8, &.{ a, b });
    }
    return std.mem.concat(allocator, u8, &.{ a, &[_]u8{path_sep}, b });
}

/// Returns `true` if `path` is absolute on the target OS.
pub fn isAbsolute(path: []const u8) bool {
    if (path.len == 0) return false;
    if (builtin.os.tag == .windows) {
        if (path.len >= 2 and path[1] == ':') return true;
        return path[0] == '\\' or path[0] == '/';
    }
    return path[0] == '/';
}

/// Resolves a relative `path` against `currentDir`, or duplicates `path` if already absolute.
pub fn absolutize(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (isAbsolute(path)) return allocator.dupe(u8, path);
    const cwd = try currentDir(allocator);
    defer allocator.free(cwd);
    return join2(allocator, cwd, path);
}
