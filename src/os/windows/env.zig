//! Windows environment variable backend using GetEnvironmentVariableW / SetEnvironmentVariableW.

const std = @import("std");

const ERROR_ENVVAR_NOT_FOUND: u32 = 203;

extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) callconv(.winapi) u32;
extern "kernel32" fn SetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpValue: ?[*:0]const u16,
) callconv(.winapi) c_int;

fn utf8ToUtf16LeZ(comptime N: usize, buf: *[N]u16, input: []const u8) ![:0]const u16 {
    if (input.len >= N) return error.NameTooLong;
    const len = try std.unicode.utf8ToUtf16Le(buf[0 .. N - 1], input);
    buf[len] = 0;
    return buf[0..len :0];
}

/// Returns an owned UTF-8 copy of environment variable `key`, or `null` if unset.
pub fn get(allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    var key_buf: [512]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);

    var stack_val: [512]u16 = undefined;
    const needed = GetEnvironmentVariableW(key_w.ptr, &stack_val, @intCast(stack_val.len));
    if (needed == 0) {
        if (GetLastError() == ERROR_ENVVAR_NOT_FOUND) return null;
        return try allocator.dupe(u8, "");
    }
    if (needed < stack_val.len) {
        return try std.unicode.utf16LeToUtf8Alloc(allocator, stack_val[0..needed]);
    }

    // Value exceeded stack buffer: allocate exact UTF-16LE buffer (`needed` includes NUL).
    const heap_val = try allocator.alloc(u16, needed);
    defer allocator.free(heap_val);
    const written = GetEnvironmentVariableW(key_w.ptr, heap_val.ptr, @intCast(heap_val.len));
    if (written == 0) {
        if (GetLastError() == ERROR_ENVVAR_NOT_FOUND) return null;
        return try allocator.dupe(u8, "");
    }
    const actual_len = @min(@as(usize, written), heap_val.len);
    return try std.unicode.utf16LeToUtf8Alloc(allocator, heap_val[0..actual_len]);
}

/// Sets environment variable `key` to `value` for the current process.
pub fn set(key: []const u8, value: []const u8) !void {
    var key_buf: [512]u16 = undefined;
    var val_buf: [4096]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);
    const val_w = try utf8ToUtf16LeZ(4096, &val_buf, value);

    if (SetEnvironmentVariableW(key_w.ptr, val_w.ptr) == 0) {
        return error.SetEnvironmentFailed;
    }
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) !void {
    var key_buf: [512]u16 = undefined;
    const key_w = try utf8ToUtf16LeZ(512, &key_buf, key);

    if (SetEnvironmentVariableW(key_w.ptr, null) == 0) {
        return error.UnsetEnvironmentFailed;
    }
}
