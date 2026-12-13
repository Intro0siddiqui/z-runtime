//! OS-agnostic font cache prewarm contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/font_cache.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/font_cache.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/font_cache.zig"),
    .windows => @import("os/windows/font_cache.zig"),
    else => @compileError("z-runtime/font_cache: unsupported target OS"),
};

comptime {
    safety.verifyBackend("font_cache", os_impl, &.{
        "prewarm",
    });
}

/// Prewarms the platform font cache if required (Linux Fontconfig hook;
/// no-op on macOS CoreText and Windows DirectWrite).
pub fn prewarm() void {
    os_impl.prewarm();
}
