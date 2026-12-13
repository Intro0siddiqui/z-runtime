//! Linux process environment variable backend (`getenv`/`setenv`/`unsetenv`).

const std = @import("std");
const safety = @import("../../safety.zig");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

pub const Error = error{
    InvalidKey,
    InvalidValue,
    KeyTooLong,
    ValueTooLong,
    EnvSetFailed,
    EnvUnsetFailed,
};

fn validateKey(key: []const u8) Error!void {
    if (key.len == 0) return error.InvalidKey;
    if (std.mem.indexOfAny(u8, key, &.{ 0, '=' }) != null) return error.InvalidKey;
}

/// Returns an owned copy of environment variable `key`, or `null` if unset.
pub fn get(allocator: std.mem.Allocator, key: []const u8) (Error || std.mem.Allocator.Error)!?[]u8 {
    try validateKey(key);
    const zkey = safety.BoundedBuf(512).fromSlice(key) catch return error.KeyTooLong;
    const ptr = getenv(zkey.sliceZ().ptr) orelse return null;
    return try allocator.dupe(u8, std.mem.span(ptr));
}

/// Sets environment variable `key` to `value` (overwriting any existing value).
pub fn set(key: []const u8, value: []const u8) Error!void {
    try validateKey(key);
    if (std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidValue;
    const zkey = safety.BoundedBuf(512).fromSlice(key) catch return error.KeyTooLong;
    const zval = safety.BoundedBuf(4096).fromSlice(value) catch return error.ValueTooLong;
    if (setenv(zkey.sliceZ().ptr, zval.sliceZ().ptr, 1) != 0) {
        return error.EnvSetFailed;
    }
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) Error!void {
    try validateKey(key);
    const zkey = safety.BoundedBuf(512).fromSlice(key) catch return error.KeyTooLong;
    if (unsetenv(zkey.sliceZ().ptr) != 0) {
        return error.EnvUnsetFailed;
    }
}
