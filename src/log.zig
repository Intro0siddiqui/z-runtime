//! OS-agnostic zero-heap structured logger built on `time`, `process`, and `safety.BoundedBuf`.

const std = @import("std");
const types = @import("types.zig");
const time = @import("time.zig");
const process = @import("process.zig");
const safety = @import("safety.zig");

pub const Level = types.LogLevel;

var min_level: std.atomic.Value(u8) = std.atomic.Value(u8).init(@intFromEnum(Level.info));

/// Sets the minimum log level emitted to stderr.
pub fn setMinLevel(level: Level) void {
    min_level.store(@intFromEnum(level), .release);
}

/// Returns the active minimum log level.
pub fn getMinLevel() Level {
    return @enumFromInt(min_level.load(.acquire));
}

/// Formats a structured log line into a bounded stack buffer (`safety.BoundedBuf`)
/// and writes it directly to stderr without heap allocation.
pub fn write(level: Level, scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (@intFromEnum(level) < min_level.load(.acquire)) return;

    var buf = safety.BoundedBuf(1024).init();
    var line_buf: [1024]u8 = undefined;
    const formatted = std.fmt.bufPrint(&line_buf, "[{d}][{s}][pid={d} tid={d}][{s}] " ++ fmt ++ "\n", .{
        time.realtimeSecs(),
        level.tag(),
        process.pid(),
        process.tid(),
        scope,
    } ++ args) catch |e| switch (e) {
        error.NoSpaceLeft => line_buf[0..],
    };

    buf.appendSlice(formatted) catch {};
    process.writeStderr(buf.slice()) catch {};
}

pub fn debug(scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    write(.debug, scope, fmt, args);
}

pub fn info(scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    write(.info, scope, fmt, args);
}

pub fn warn(scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    write(.warn, scope, fmt, args);
}

pub fn err(scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    write(.err, scope, fmt, args);
}

test "log level filtering" {
    const prev = getMinLevel();
    defer setMinLevel(prev);
    setMinLevel(.warn);
    try std.testing.expectEqual(Level.warn, getMinLevel());
    // Debug message is filtered out (no stderr output, no crash).
    debug("test", "filtered {d}", .{42});
}
