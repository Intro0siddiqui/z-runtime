//! Windows environment variable backend using GetEnvironmentVariableW / SetEnvironmentVariableW.

const std = @import("std");

const ERROR_ENVVAR_NOT_FOUND: u32 = 203;

extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn SetLastError(dwErrCode: u32) callconv(.winapi) void;
extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) callconv(.winapi) u32;
extern "kernel32" fn SetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpValue: ?[*:0]const u16,
) callconv(.winapi) c_int;

fn validateKey(key: []const u8) !void {
    if (key.len == 0) return error.InvalidKey;
    if (std.mem.indexOfAny(u8, key, &.{ 0, '=' }) != null) return error.InvalidKey;
}

fn utf8ToUtf16LeZ(comptime N: usize, buf: *[N]u16, input: []const u8) ![:0]const u16 {
    if (std.mem.indexOfScalar(u8, input, 0) != null) return error.InvalidValue;
    if (input.len >= N) return error.NameTooLong;
    const len = try std.unicode.utf8ToUtf16Le(buf[0 .. N - 1], input);
    buf[len] = 0;
    return buf[0..len :0];
}

/// Returns an owned UTF-8 copy of environment variable `key`, or `null` if unset.
pub fn get(allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    try validateKey(key);
    var key_buf: [512]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);

    var stack_val: [512]u16 = undefined;
    SetLastError(0);
    const needed = GetEnvironmentVariableW(key_w.ptr, &stack_val, @intCast(stack_val.len));
    if (needed == 0) {
        if (GetLastError() == ERROR_ENVVAR_NOT_FOUND) return null;
        return try allocator.dupe(u8, "");
    }
    if (needed < stack_val.len) {
        return try std.unicode.utf16LeToUtf8Alloc(allocator, stack_val[0..needed]);
    }

    // Value exceeded stack buffer: loop in case another thread concurrently grows the variable.
    var cap: usize = needed;
    while (true) {
        const heap_val = try allocator.alloc(u16, cap);
        defer allocator.free(heap_val);
        SetLastError(0);
        const written = GetEnvironmentVariableW(key_w.ptr, heap_val.ptr, @intCast(heap_val.len));
        if (written == 0) {
            if (GetLastError() == ERROR_ENVVAR_NOT_FOUND) return null;
            return try allocator.dupe(u8, "");
        }
        if (written < heap_val.len) {
            return try std.unicode.utf16LeToUtf8Alloc(allocator, heap_val[0..written]);
        }
        cap = if (written > heap_val.len) written else heap_val.len + 1;
    }
}

/// Sets environment variable `key` to `value` for the current process.
/// Falls back to `std.heap.page_allocator` when `value` exceeds 4096 UTF-16LE code units.
pub fn set(key: []const u8, value: []const u8) !void {
    try validateKey(key);
    if (std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidValue;

    var key_buf: [512]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);

    if (value.len < 4096) {
        var val_buf: [4096]u16 = undefined;
        const val_w = try utf8ToUtf16LeZ(4096, &val_buf, value);
        if (SetEnvironmentVariableW(key_w.ptr, val_w.ptr) == 0) {
            return error.SetEnvironmentFailed;
        }
        return;
    }

    const heap_val = try std.heap.page_allocator.alloc(u16, value.len + 1);
    defer std.heap.page_allocator.free(heap_val);
    const len = try std.unicode.utf8ToUtf16Le(heap_val[0..value.len], value);
    heap_val[len] = 0;

    if (SetEnvironmentVariableW(key_w.ptr, @ptrCast(heap_val.ptr)) == 0) {
        return error.SetEnvironmentFailed;
    }
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) !void {
    try validateKey(key);
    var key_buf: [512]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);

    if (SetEnvironmentVariableW(key_w.ptr, null) == 0) {
        return error.UnsetEnvironmentFailed;
    }
}
