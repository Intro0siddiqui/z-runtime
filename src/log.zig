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
    return std.enums.fromInt(Level, min_level.load(.acquire)) orelse .info;
}

/// Formats a structured log line into `out`, tracking exact written bytes on
/// truncation so uninitialized memory is never exposed and the line always
/// terminates with `'\n'`.
fn formatLine(
    out: []u8,
    level: Level,
    scope: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) []const u8 {
    if (out.len == 0) return out[0..0];

    var writer = std.Io.Writer.fixed(out);
    writer.print("[{d}][{s}][pid={d} tid={d}][{s}] " ++ fmt ++ "\n", .{
        time.realtimeSecs(),
        level.tag(),
        process.pid(),
        process.tid(),
        scope,
    } ++ args) catch {
        const written = writer.end;
        if (written >= out.len) {
            out[out.len - 1] = '\n';
            return out[0..out.len];
        }
        out[written] = '\n';
        return out[0 .. written + 1];
    };
    return writer.buffered();
}

/// Formats a structured log line into a bounded stack buffer (`safety.BoundedBuf`)
/// and writes it directly to stderr without heap allocation.
pub fn write(level: Level, scope: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (@intFromEnum(level) < min_level.load(.acquire)) return;

    var buf = safety.BoundedBuf(1024).init();
    var line_buf: [1024]u8 = [_]u8{0} ** 1024;
    const formatted = formatLine(&line_buf, level, scope, fmt, args);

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

test "log truncation tracks exact written bytes and terminates with newline" {
    var small_buf: [64]u8 = [_]u8{0xAA} ** 64;
    const long_payload = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnopqrstuvwxyz0123456789";
    const line = formatLine(&small_buf, .info, "trunc", "payload={s}", .{long_payload});
    try std.testing.expect(line.len > 0);
    try std.testing.expect(line.len <= small_buf.len);
    try std.testing.expectEqual(@as(u8, '\n'), line[line.len - 1]);
    try std.testing.expect(std.mem.indexOfScalar(u8, line, 0xAA) == null);
}
