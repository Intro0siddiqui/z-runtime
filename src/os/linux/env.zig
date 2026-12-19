//! Linux process environment variable backend (`getenv`/`setenv`/`unsetenv`).

const std = @import("std");
const safety = @import("../../safety.zig");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

var env_mutex: std.atomic.Mutex = .unlocked;

fn lockEnv() void {
    while (!env_mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
}

fn unlockEnv() void {
    env_mutex.unlock();
}

pub const Error = error{
    InvalidKey,
    InvalidValue,
    KeyTooLong,
    ValueTooLong,
    OutOfMemory,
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

    lockEnv();
    defer unlockEnv();
    const ptr = getenv(zkey.sliceZ().ptr) orelse return null;
    return try allocator.dupe(u8, std.mem.span(ptr));
}

/// Sets environment variable `key` to `value` (overwriting any existing value).
/// Falls back to `std.heap.page_allocator` when `value` exceeds 4096 bytes.
pub fn set(key: []const u8, value: []const u8) Error!void {
    try validateKey(key);
    if (std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidValue;
    const zkey = safety.BoundedBuf(512).fromSlice(key) catch return error.KeyTooLong;

    if (value.len <= 4096) {
        const zval = safety.BoundedBuf(4096).fromSlice(value) catch return error.ValueTooLong;
        lockEnv();
        defer unlockEnv();
        if (setenv(zkey.sliceZ().ptr, zval.sliceZ().ptr, 1) != 0) {
            return error.EnvSetFailed;
        }
        return;
    }

    const heap_val = dupeZ(std.heap.page_allocator, value) catch return error.OutOfMemory;
    defer std.heap.page_allocator.free(heap_val);

    lockEnv();
    defer unlockEnv();
    if (setenv(zkey.sliceZ().ptr, heap_val.ptr, 1) != 0) {
        return error.EnvSetFailed;
    }
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) Error!void {
    try validateKey(key);
    const zkey = safety.BoundedBuf(512).fromSlice(key) catch return error.KeyTooLong;

    lockEnv();
    defer unlockEnv();
    if (unsetenv(zkey.sliceZ().ptr) != 0) {
        return error.EnvUnsetFailed;
    }
}

/// Zig 0.17 removed `Allocator.dupeZ`; duplicate `s` with a trailing NUL.
fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const dup = try allocator.dupe(u8, s);
    defer allocator.free(dup);
    const z = try allocator.alloc(u8, dup.len + 1);
    @memcpy(z[0..dup.len], dup);
    z[dup.len] = 0;
    return z[0..dup.len :0];
}
