//! macOS/Darwin standard directory resolution.

const std = @import("std");
const env = @import("env.zig");

fn getHome(allocator: std.mem.Allocator) ![]u8 {
    const home = (try env.get(allocator, "HOME")) orelse return error.HomeDirNotFound;
    if (home.len == 0) {
        allocator.free(home);
        return error.HomeDirNotFound;
    }
    return home;
}

/// Returns `$HOME/Library/Application Support/<app_name>` (caller owns memory).
pub fn profileDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    const home = try getHome(allocator);
    defer allocator.free(home);
    return std.mem.concat(allocator, u8, &.{ home, "/Library/Application Support/", app_name });
}

/// Returns `$HOME/Library/Caches/<app_name>` (caller owns memory).
pub fn cacheDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    const home = try getHome(allocator);
    defer allocator.free(home);
    return std.mem.concat(allocator, u8, &.{ home, "/Library/Caches/", app_name });
}

/// Returns `$HOME/Library/Application Support/<app_name>` (caller owns memory).
pub fn dataDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return profileDir(allocator, app_name);
}

/// Returns `$HOME/Downloads` (caller owns memory).
pub fn downloadsDir(allocator: std.mem.Allocator) ![]u8 {
    const home = try getHome(allocator);
    defer allocator.free(home);
    return std.mem.concat(allocator, u8, &.{ home, "/Downloads" });
}

/// Returns `$TMPDIR` (if set and non-empty) or `"/tmp"` (caller owns memory).
pub fn tempDir(allocator: std.mem.Allocator) ![]u8 {
    if (try env.get(allocator, "TMPDIR")) |tmpdir| {
        if (tmpdir.len > 0) return tmpdir;
        allocator.free(tmpdir);
    }
    return allocator.dupe(u8, "/tmp");
}

/// Returns the current working directory via `std.c.getcwd` (caller owns memory).
pub fn currentDir(allocator: std.mem.Allocator) ![]u8 {
    var buf: [4096]u8 = undefined;
    _ = std.c.getcwd(&buf, buf.len) orelse return error.GetCwdFailed;
    const slice = std.mem.sliceTo(&buf, 0);
    return allocator.dupe(u8, slice);
}
