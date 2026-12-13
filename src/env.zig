//! OS-agnostic environment variable contract with RAII `ScopedEnv`.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/env.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/env.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/env.zig"),
    .windows => @import("os/windows/env.zig"),
    else => @compileError("z-runtime/env: unsupported target OS"),
};

comptime {
    safety.verifyBackend("env", os_impl, &.{
        "get",
        "set",
        "unset",
    });
}

/// Returns an owned copy of environment variable `key`, or `null` if unset.
pub fn get(allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    return os_impl.get(allocator, key);
}

/// Returns an owned copy of `key` only if set and non-empty, otherwise `null`.
pub fn getNonEmpty(allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    const val = (try os_impl.get(allocator, key)) orelse return null;
    if (val.len == 0) {
        allocator.free(val);
        return null;
    }
    return val;
}

/// Returns `true` if `key` is set to a truthy value (`1`, `true`, `yes`, `on`, case-insensitive).
pub fn isTruthy(key: []const u8) bool {
    var stack_buf: [256]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&stack_buf);
    const val = (os_impl.get(fba.allocator(), key) catch return false) orelse return false;
    return std.ascii.eqlIgnoreCase(val, "1") or
        std.ascii.eqlIgnoreCase(val, "true") or
        std.ascii.eqlIgnoreCase(val, "yes") or
        std.ascii.eqlIgnoreCase(val, "on");
}

/// Sets environment variable `key` to `value` for the current process.
pub fn set(key: []const u8, value: []const u8) !void {
    return os_impl.set(key, value);
}

/// Removes environment variable `key` from the current process.
pub fn unset(key: []const u8) !void {
    return os_impl.unset(key);
}

/// RAII environment override that restores the prior value (or unsets it) on `deinit()`.
pub const ScopedEnv = struct {
    allocator: std.mem.Allocator,
    key: []u8,
    previous: ?[]u8,

    pub fn init(allocator: std.mem.Allocator, key: []const u8, new_value: ?[]const u8) !ScopedEnv {
        const key_copy = try allocator.dupe(u8, key);
        errdefer allocator.free(key_copy);

        const prev = try get(allocator, key);
        errdefer if (prev) |p| allocator.free(p);

        if (new_value) |v| {
            try set(key, v);
        } else {
            try unset(key);
        }

        return .{
            .allocator = allocator,
            .key = key_copy,
            .previous = prev,
        };
    }

    pub fn deinit(self: *ScopedEnv) void {
        if (self.previous) |prev| {
            set(self.key, prev) catch {};
            self.allocator.free(prev);
        } else {
            unset(self.key) catch {};
        }
        self.allocator.free(self.key);
        self.key = &.{};
        self.previous = null;
    }
};
