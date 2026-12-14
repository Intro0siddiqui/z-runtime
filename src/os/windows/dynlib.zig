//! Windows dynamic library loader backend using LoadLibraryW / GetProcAddress.

const std = @import("std");
const windows = std.os.windows;
const safety = @import("../../safety.zig");

const LibTag = struct {};

pub const Handle = safety.OwnedHandle(LibTag, ?windows.HMODULE, null);

const TH32CS_SNAPMODULE: u32 = 0x00000008;
const MAX_MODULE_NAME32: usize = 255;
const MAX_PATH: usize = 260;

const MODULEENTRY32W = extern struct {
    dwSize: u32,
    th32ModuleID: u32,
    th32ProcessID: u32,
    GlblcntUsage: u32,
    ProccntUsage: u32,
    modBaseAddr: ?[*]u8,
    modBaseSize: u32,
    hModule: ?windows.HMODULE,
    szModule: [MAX_MODULE_NAME32 + 1]u16,
    szExePath: [MAX_PATH]u16,
};

extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn FreeLibrary(hLibModule: windows.HMODULE) callconv(.winapi) c_int;
extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetModuleHandleW(lpModuleName: ?[*:0]const u16) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn CreateToolhelp32Snapshot(dwFlags: u32, th32ProcessID: u32) callconv(.winapi) windows.HANDLE;
extern "kernel32" fn Module32FirstW(hSnapshot: windows.HANDLE, lpme: *MODULEENTRY32W) callconv(.winapi) c_int;
extern "kernel32" fn Module32NextW(hSnapshot: windows.HANDLE, lpme: *MODULEENTRY32W) callconv(.winapi) c_int;
extern "kernel32" fn CloseHandle(hObject: windows.HANDLE) callconv(.winapi) c_int;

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

/// Looks up a raw symbol pointer in the current executable module and all loaded DLLs
/// via `GetModuleHandleW(null)` followed by `CreateToolhelp32Snapshot` module enumeration.
pub fn lookupProcessGlobalRaw(symbol_name: []const u8) ?*anyopaque {
    const name_buf = safety.BoundedBuf(512).fromCStrSlice(symbol_name) catch return null;
    const sym_z = name_buf.sliceZ().ptr;

    if (GetModuleHandleW(null)) |exe_mod| {
        if (GetProcAddress(exe_mod, sym_z)) |sym| return sym;
    }

    const snap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, 0);
    if (snap == windows.INVALID_HANDLE_VALUE) return null;
    defer _ = CloseHandle(snap);

    var entry: MODULEENTRY32W = std.mem.zeroes(MODULEENTRY32W);
    entry.dwSize = @sizeOf(MODULEENTRY32W);

    if (Module32FirstW(snap, &entry) == 0) return null;
    while (true) {
        if (entry.hModule) |mod| {
            if (GetProcAddress(mod, sym_z)) |sym| return sym;
        }
        entry.dwSize = @sizeOf(MODULEENTRY32W);
        if (Module32NextW(snap, &entry) == 0) break;
    }
    return null;
}
