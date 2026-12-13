//! Windows standard directories backend (%LOCALAPPDATA%, %USERPROFILE%, GetTempPathW, GetCurrentDirectoryW).

const std = @import("std");
const env = @import("env.zig");

extern "kernel32" fn GetTempPathW(nBufferLength: u32, lpBuffer: [*]u16) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentDirectoryW(nBufferLength: u32, lpBuffer: [*]u16) callconv(.winapi) u32;

fn localAppDataBase(allocator: std.mem.Allocator) ![]u8 {
    if (try env.get(allocator, "LOCALAPPDATA")) |local| {
        if (local.len > 0) return local;
        allocator.free(local);
    }
    if (try env.get(allocator, "USERPROFILE")) |profile| {
        defer allocator.free(profile);
        if (profile.len > 0) {
            return joinBackslash(allocator, profile, "AppData\\Local");
        }
    }
    return error.EnvironmentVariableNotFound;
}

fn joinBackslash(allocator: std.mem.Allocator, a: []const u8, b: []const u8) ![]u8 {
    if (a.len == 0) return allocator.dupe(u8, b);
    if (b.len == 0) return allocator.dupe(u8, a);
    if (a[a.len - 1] == '\\' or a[a.len - 1] == '/') {
        return std.mem.concat(allocator, u8, &.{ a, b });
    }
    return std.mem.concat(allocator, u8, &.{ a, "\\", b });
}

/// Returns `%LOCALAPPDATA%\<app_name>` (or `%USERPROFILE%\AppData\Local\<app_name>`).
pub fn profileDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    const base = try localAppDataBase(allocator);
    defer allocator.free(base);
    return joinBackslash(allocator, base, app_name);
}

/// Returns `%LOCALAPPDATA%\<app_name>\Cache`.
pub fn cacheDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    const prof = try profileDir(allocator, app_name);
    defer allocator.free(prof);
    return joinBackslash(allocator, prof, "Cache");
}

/// Returns `%LOCALAPPDATA%\<app_name>`.
pub fn dataDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return profileDir(allocator, app_name);
}

/// Returns `%USERPROFILE%\Downloads`.
pub fn downloadsDir(allocator: std.mem.Allocator) ![]u8 {
    const profile = (try env.get(allocator, "USERPROFILE")) orelse return error.EnvironmentVariableNotFound;
    defer allocator.free(profile);
    if (profile.len == 0) return error.EnvironmentVariableNotFound;
    return joinBackslash(allocator, profile, "Downloads");
}

/// Returns the Windows temporary directory via `GetTempPathW` (with `%TEMP%` fallback).
pub fn tempDir(allocator: std.mem.Allocator) ![]u8 {
    var stack_buf: [512]u16 = undefined;
    const len = GetTempPathW(@intCast(stack_buf.len), &stack_buf);
    if (len > 0 and len < stack_buf.len) {
        var trimmed_len: usize = len;
        // Strip trailing backslash unless it is a root drive like "C:\"
        if (trimmed_len > 3 and (stack_buf[trimmed_len - 1] == '\\' or stack_buf[trimmed_len - 1] == '/')) {
            trimmed_len -= 1;
        }
        return std.unicode.utf16LeToUtf8Alloc(allocator, stack_buf[0..trimmed_len]);
    }
    if (len >= stack_buf.len) {
        const heap_buf = try allocator.alloc(u16, len + 1);
        defer allocator.free(heap_buf);
        const len2 = GetTempPathW(@intCast(heap_buf.len), heap_buf.ptr);
        if (len2 > 0 and len2 < heap_buf.len) {
            var trimmed_len: usize = len2;
            if (trimmed_len > 3 and (heap_buf[trimmed_len - 1] == '\\' or heap_buf[trimmed_len - 1] == '/')) {
                trimmed_len -= 1;
            }
            return std.unicode.utf16LeToUtf8Alloc(allocator, heap_buf[0..trimmed_len]);
        }
    }
    if (try env.get(allocator, "TEMP")) |t| {
        if (t.len > 0) return t;
        allocator.free(t);
    }
    return error.TempDirUnavailable;
}

/// Returns the current working directory via `GetCurrentDirectoryW`.
pub fn currentDir(allocator: std.mem.Allocator) ![]u8 {
    var stack_buf: [512]u16 = undefined;
    const len = GetCurrentDirectoryW(@intCast(stack_buf.len), &stack_buf);
    if (len == 0) return error.CurrentDirUnavailable;
    if (len < stack_buf.len) {
        return std.unicode.utf16LeToUtf8Alloc(allocator, stack_buf[0..len]);
    }

    const heap_buf = try allocator.alloc(u16, len);
    defer allocator.free(heap_buf);
    const len2 = GetCurrentDirectoryW(@intCast(heap_buf.len), heap_buf.ptr);
    if (len2 == 0 or len2 >= heap_buf.len) return error.CurrentDirUnavailable;
    return std.unicode.utf16LeToUtf8Alloc(allocator, heap_buf[0..len2]);
}
