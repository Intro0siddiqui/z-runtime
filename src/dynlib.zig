//! OS-agnostic dynamic library loader contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/dynlib.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/dynlib.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/dynlib.zig"),
    .windows => @import("os/windows/dynlib.zig"),
    else => @compileError("z-runtime/dynlib: unsupported target OS"),
};

comptime {
    safety.verifyBackend("dynlib", os_impl, &.{
        "Handle",
        "sharedLibExt",
        "open",
        "close",
        "lookupRaw",
        "lookupProcessGlobalRaw",
    });
}

pub const Handle = os_impl.Handle;

/// Returns the platform's canonical shared library suffix (`.so`, `.dylib`, or `.dll`).
pub fn sharedLibExt() []const u8 {
    return os_impl.sharedLibExt();
}

/// Portable owned dynamic library handle.
pub const Library = struct {
    handle: Handle,

    /// Opens a shared library by exact path or platform search name.
    pub fn open(path: []const u8) !Library {
        return .{ .handle = try os_impl.open(path) };
    }

    /// Searches `search_dirs` for `base_name` (automatically trying `base_name`
    /// as-is and with the platform shared library extension if missing),
    /// finally falling back to the OS default loader search path.
    pub fn openFirst(
        allocator: std.mem.Allocator,
        base_name: []const u8,
        search_dirs: []const []const u8,
    ) !Library {
        const ext = sharedLibExt();
        const has_ext = std.mem.endsWith(u8, base_name, ext) or
            std.mem.indexOf(u8, base_name, ".so.") != null;

        const sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';
        const file_name = if (has_ext)
            try allocator.dupe(u8, base_name)
        else
            try std.mem.concat(allocator, u8, &.{ base_name, ext });
        defer allocator.free(file_name);

        for (search_dirs) |dir| {
            if (dir.len == 0) continue;
            const full = if (dir[dir.len - 1] == '/' or dir[dir.len - 1] == '\\')
                try std.mem.concat(allocator, u8, &.{ dir, file_name })
            else
                try std.mem.concat(allocator, u8, &.{ dir, &[_]u8{sep}, file_name });
            defer allocator.free(full);

            if (open(full)) |lib| {
                return lib;
            } else |_| {}
        }

        // Fall back to OS loader search path.
        return open(file_name);
    }

    /// Looks up a typed symbol (typically a function pointer type) in this library.
    pub fn lookup(self: *const Library, comptime T: type, symbol_name: []const u8) ?T {
        const raw_ptr = os_impl.lookupRaw(self.handle, symbol_name) orelse return null;
        return @ptrCast(@alignCast(raw_ptr));
    }

    /// Closes the library handle (safe against double-close).
    pub fn close(self: *Library) void {
        os_impl.close(&self.handle);
    }
};

/// Looks up a symbol across already-loaded process modules (`RTLD_DEFAULT` on
/// POSIX, `GetModuleHandleW(null)` on Windows).
pub fn lookupProcessGlobal(comptime T: type, symbol_name: []const u8) ?T {
    const raw_ptr = os_impl.lookupProcessGlobalRaw(symbol_name) orelse return null;
    return @ptrCast(@alignCast(raw_ptr));
}
