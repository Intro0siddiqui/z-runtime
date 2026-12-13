//! OS-agnostic virtual memory protection contract (`mprotect` / `VirtualProtect`).
//! Dispatches at comptime to `src/os/{linux,macos,windows}/mem.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");
const types = @import("types.zig");

pub const Protection = types.Protection;

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/mem.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/mem.zig"),
    .windows => @import("os/windows/mem.zig"),
    else => @compileError("z-runtime/mem: unsupported target OS"),
};

comptime {
    safety.verifyBackend("mem", os_impl, &.{
        "pageSize",
        "protect",
    });
}

/// Returns the OS virtual memory page size in bytes (at least 4096).
pub fn pageSize() usize {
    return os_impl.pageSize();
}

/// Updates memory page protection on `[ptr, ptr + len)`.
/// Enforces at comptime that `ptr` has at least 4096-byte alignment (`Rule 7`).
pub fn protect(ptr: [*]align(4096) u8, len: usize, prot: Protection) !void {
    comptime safety.assertPageAlignedPtr(@TypeOf(ptr));
    if (len == 0) return error.InvalidLength;
    return os_impl.protect(ptr, len, prot);
}
