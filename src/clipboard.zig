//! OS-agnostic system clipboard text read/write contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/clipboard.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/clipboard.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/clipboard.zig"),
    .windows => @import("os/windows/clipboard.zig"),
    else => @compileError("z-runtime/clipboard: unsupported target OS"),
};

comptime {
    safety.verifyBackend("clipboard", os_impl, &.{
        "readText",
        "writeText",
    });
    safety.verifyModule("clipboard", @This());
}

/// Reads UTF-8 text from the system clipboard into `out_buf` and returns the
/// populated slice.
pub fn readText(out_buf: []u8) ![]const u8 {
    return os_impl.readText(out_buf);
}

/// Writes UTF-8 text to the system clipboard.
pub fn writeText(text: []const u8) !void {
    return os_impl.writeText(text);
}

test "clipboard: module API exports and safety contract" {
    const std = @import("std");
    try std.testing.expect(@hasDecl(@This(), "readText"));
    try std.testing.expect(@hasDecl(@This(), "writeText"));
    const read_info = @typeInfo(@TypeOf(readText)).@"fn";
    try std.testing.expectEqual(@as(usize, 1), read_info.param_types.len);
    const write_info = @typeInfo(@TypeOf(writeText)).@"fn";
    try std.testing.expectEqual(@as(usize, 1), write_info.param_types.len);
    try std.testing.expect(@typeInfo(read_info.return_type.?) == .error_union);
    try std.testing.expect(@typeInfo(write_info.return_type.?) == .error_union);
}
