//! OS-agnostic crash signal / exception handler contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/signal.zig`.

const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/signal.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/signal.zig"),
    .windows => @import("os/windows/signal.zig"),
    else => @compileError("z-runtime/signal: unsupported target OS"),
};

comptime {
    safety.verifyBackend("signal", os_impl, &.{
        "installCrashHandler",
        "isCrashHandlerInstalled",
    });
}

/// Installs an async-signal-safe (POSIX) or vectored exception (Windows) crash
/// handler that records crash diagnostics to `log_path` before terminating.
pub fn installCrashHandler(log_path: []const u8) !void {
    return os_impl.installCrashHandler(log_path);
}

/// Returns `true` if `installCrashHandler` has succeeded in this process.
pub fn isCrashHandlerInstalled() bool {
    return os_impl.isCrashHandlerInstalled();
}
