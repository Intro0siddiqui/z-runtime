//! Windows dynamic library loader backend using LoadLibraryW / GetProcAddress.

const std = @import("std");
const windows = std.os.windows;
const safety = @import("../../safety.zig");

const LibTag = struct {};

pub const Handle = safety.OwnedHandle(LibTag, ?windows.HMODULE, null);

extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn FreeLibrary(hLibModule: windows.HMODULE) callconv(.winapi) c_int;
extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetModuleHandleW(lpModuleName: ?[*:0]const u16) callconv(.winapi) ?windows.HMODULE;

/// Returns the Windows shared library suffix.
pub fn sharedLibExt() []const u8 {
    return ".dll";
}

/// Loads a dynamic library by UTF-8 path or search name via `LoadLibraryW`.
pub fn open(path: []const u8) !Handle {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) {
        return error.InvalidPath;
    }
    var path_buf: [512]u16 = undefined;
    if (path.len >= path_buf.len) return error.NameTooLong;
    const len = try std.unicode.utf8ToUtf16Le(path_buf[0 .. path_buf.len - 1], path);
    path_buf[len] = 0;

    const mod = LoadLibraryW(path_buf[0..len :0].ptr) orelse return error.LoadLibraryFailed;
    return Handle.fromRaw(mod);
}

/// Unloads the dynamic library handle and invalidates it.
pub fn close(handle: *Handle) void {
    if (handle.take()) |opt_mod| {
        if (opt_mod) |mod| {
            _ = FreeLibrary(mod);
        }
    }
}

/// Looks up a raw symbol pointer inside `handle` via `GetProcAddress`.
pub fn lookupRaw(handle: Handle, symbol_name: []const u8) ?*anyopaque {
    if (!handle.isValid()) return null;
    const mod = handle.raw() orelse return null;
    const name_buf = safety.BoundedBuf(512).fromCStrSlice(symbol_name) catch return null;
    return GetProcAddress(mod, name_buf.sliceZ().ptr);
}

/// Looks up a raw symbol pointer in the current executable module via `GetModuleHandleW(null)`.
pub fn lookupProcessGlobalRaw(symbol_name: []const u8) ?*anyopaque {
    const mod = GetModuleHandleW(null) orelse return null;
    const name_buf = safety.BoundedBuf(512).fromCStrSlice(symbol_name) catch return null;
    return GetProcAddress(mod, name_buf.sliceZ().ptr);
}
