//! macOS/Darwin dynamic library loader (`dlopen`/`dlsym`/`dlclose`).

const safety = @import("../../safety.zig");

const LibTag = struct {};

/// Nominal owned dynamic library handle (`null` is invalid).
pub const Handle = safety.OwnedHandle(LibTag, ?*anyopaque, null);

const RTLD_LAZY: c_int = 0x1;
const RTLD_LOCAL: c_int = 0x4;

extern "c" fn dlopen(path: ?[*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlclose(handle: *anyopaque) c_int;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;

/// Returns the macOS shared library file extension.
pub fn sharedLibExt() []const u8 {
    return ".dylib";
}

/// Opens a shared library by path or dyld search name (`RTLD_LAZY | RTLD_LOCAL`).
pub fn open(path: []const u8) !Handle {
    const zpath = try safety.BoundedBuf(4096).fromSlice(path);
    const raw = dlopen(zpath.sliceZ().ptr, RTLD_LAZY | RTLD_LOCAL) orelse return error.LibraryLoadFailed;
    return Handle.fromRaw(raw);
}

/// Closes a dynamic library handle and invalidates it (safe against double-close).
pub fn close(handle: *Handle) void {
    if (handle.take()) |maybe_ptr| {
        if (maybe_ptr) |ptr| {
            _ = dlclose(ptr);
        }
    }
}

/// Looks up a raw symbol pointer inside `handle`.
pub fn lookupRaw(handle: Handle, symbol_name: []const u8) ?*anyopaque {
    if (!handle.isValid()) return null;
    const zsym = safety.BoundedBuf(512).fromSlice(symbol_name) catch return null;
    return dlsym(handle.raw(), zsym.sliceZ().ptr);
}

/// Looks up a raw symbol pointer across already-loaded process modules.
/// On macOS/Darwin, `RTLD_DEFAULT` is `(void *)-2`.
pub fn lookupProcessGlobalRaw(symbol_name: []const u8) ?*anyopaque {
    const zsym = safety.BoundedBuf(512).fromSlice(symbol_name) catch return null;
    const rtld_default: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
    return dlsym(rtld_default, zsym.sliceZ().ptr);
}
