//! Linux dynamic library loader backend (`dlopen`/`dlsym`/`dlclose`).

const std = @import("std");
const safety = @import("../../safety.zig");

const LibTag = struct {};

/// Nominal owned dynamic library handle (invalid = null).
pub const Handle = safety.OwnedHandle(LibTag, ?*anyopaque, null);

const RTLD_LAZY: c_int = 0x00001;
const RTLD_LOCAL: c_int = 0x00000;

extern "c" fn dlopen(filename: ?[*:0]const u8, flags: c_int) ?*anyopaque;
extern "c" fn dlclose(handle: *anyopaque) c_int;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;

pub const Error = error{
    InvalidPath,
    NameTooLong,
    LibraryLoadFailed,
};

/// Returns the canonical Linux shared library suffix.
pub fn sharedLibExt() []const u8 {
    return ".so";
}

/// Opens a shared library using `RTLD_LAZY | RTLD_LOCAL`.
pub fn open(path: []const u8) Error!Handle {
    if (path.len == 0) return error.InvalidPath;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
    const zpath = safety.BoundedBuf(4096).fromSlice(path) catch return error.NameTooLong;
    const ptr = dlopen(zpath.sliceZ().ptr, RTLD_LAZY | RTLD_LOCAL) orelse return error.LibraryLoadFailed;
    return Handle.fromRaw(ptr);
}

/// Closes a dynamic library handle and invalidates it (safe against double-close).
pub fn close(handle: *Handle) void {
    if (handle.take()) |raw_ptr| {
        if (raw_ptr) |p| {
            _ = dlclose(p);
        }
    }
}

/// Looks up a raw symbol pointer inside `handle`.
pub fn lookupRaw(handle: Handle, symbol_name: []const u8) ?*anyopaque {
    if (!handle.isValid()) return null;
    if (symbol_name.len == 0) return null;
    if (std.mem.indexOfScalar(u8, symbol_name, 0) != null) return null;
    const zsym = safety.BoundedBuf(512).fromSlice(symbol_name) catch return null;
    return dlsym(handle.raw(), zsym.sliceZ().ptr);
}

/// Looks up a raw symbol pointer across already-loaded process modules (`RTLD_DEFAULT`).
pub fn lookupProcessGlobalRaw(symbol_name: []const u8) ?*anyopaque {
    if (symbol_name.len == 0) return null;
    if (std.mem.indexOfScalar(u8, symbol_name, 0) != null) return null;
    const zsym = safety.BoundedBuf(512).fromSlice(symbol_name) catch return null;
    return dlsym(null, zsym.sliceZ().ptr);
}
