//! macOS/Darwin environment variable implementation.

const std = @import("std");
const safety = @import("../../safety.zig");

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

/// Returns an owned copy of environment variable `key`, or `null` if unset.
pub fn get(allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    const zkey = try safety.BoundedBuf(512).fromSlice(key);
    const val_ptr = std.c.getenv(zkey.sliceZ().ptr) orelse return null;
    const val_slice = std.mem.span(val_ptr);
    return try allocator.dupe(u8, val_slice);
}

/// Sets environment variable `key` to `value` for the current process.
pub fn set(key: []const u8, value: []const u8) !void {
    const zkey = try safety.BoundedBuf(512).fromSlice(key);
    const zval = try safety.BoundedBuf(4096).fromSlice(value);
    if (setenv(zkey.sliceZ().ptr, zval.sliceZ().ptr, 1) != 0) {
        return error.EnvSetFailed;
    }
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) !void {
    const zkey = try safety.BoundedBuf(512).fromSlice(key);
    if (unsetenv(zkey.sliceZ().ptr) != 0) {
        return error.EnvUnsetFailed;
    }
}
