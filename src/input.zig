//! OS-agnostic keyboard input scancode mapping contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/input.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");
const types = @import("types.zig");

pub const KeyCode = types.KeyCode;

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/input.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/input.zig"),
    .windows => @import("os/windows/input.zig"),
    else => @compileError("z-runtime/input: unsupported target OS"),
};

comptime {
    safety.verifyBackend("input", os_impl, &.{
        "fromNativeScancode",
    });
}

/// Maps a native platform key/scancode (Linux evdev `KEY_*`, macOS Carbon
/// virtual keycode, or Windows `VK_*`) into an OS-neutral `KeyCode`.
pub fn fromNativeScancode(code: u32) KeyCode {
    return os_impl.fromNativeScancode(code);
}
