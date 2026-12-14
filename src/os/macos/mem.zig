//! macOS/Darwin virtual memory page protection implementation (`mprotect`).

const std = @import("std");
const builtin = @import("builtin");
const types = @import("../../types.zig");

/// Returns the virtual memory page size in bytes (16384 on Darwin aarch64, 4096 on Darwin x86_64,
/// or runtime `std.heap.pageSize()` on non-Darwin BSDs).
pub fn pageSize() usize {
    if (comptime builtin.os.tag.isDarwin()) {
        return switch (builtin.cpu.arch) {
            .aarch64 => 16384,
            else => 4096,
        };
    }
    return std.heap.pageSize();
}

/// Updates memory page protection on `[ptr, ptr + len)` via `std.c.mprotect`.
pub fn protect(ptr: [*]align(4096) u8, len: usize, prot: types.Protection) !void {
    if (len == 0) return error.InvalidLength;
    if (@intFromPtr(ptr) % pageSize() != 0) return error.InvalidAlignment;

    const flags: std.c.PROT = .{
        .READ = prot.read,
        .WRITE = prot.write,
        .EXEC = prot.exec,
    };

    const aligned_ptr: *align(std.heap.page_size_min) anyopaque = @ptrCast(@alignCast(ptr));
    if (std.c.mprotect(aligned_ptr, len, flags) != 0) {
        return error.MemoryProtectFailed;
    }
}
