//! OS-agnostic filesystem contract.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/fs.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");
const types = @import("types.zig");

pub const FileStat = types.FileStat;
pub const DirEntry = types.DirEntry;
pub const DirEntryKind = types.DirEntryKind;
pub const DirEntryCallback = types.DirEntryCallback;

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/fs.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/fs.zig"),
    .windows => @import("os/windows/fs.zig"),
    else => @compileError("z-runtime/fs: unsupported target OS"),
};

comptime {
    safety.verifyBackend("fs", os_impl, &.{
        "Handle",
        "openReadNoFollow",
        "openWriteCreate",
        "close",
        "read",
        "seek",
        "writeAll",
        "statFd",
        "statPath",
        "createDirAll",
        "chmodOwnerOnly",
        "atomicCopyFile",
        "appendFile",
        "unlink",
        "rename",
        "readDir",
        "listDir",
    });
}

/// Nominal owned OS file handle (cannot be confused with other handle types).
pub const Handle = os_impl.Handle;

/// Opens an existing file read-only without following a final symlink.
pub fn openReadNoFollow(path: []const u8) !Handle {
    return os_impl.openReadNoFollow(path);
}

/// Opens or creates a file for writing (truncating existing content).
pub fn openWriteCreate(path: []const u8, mode: u32) !Handle {
    return os_impl.openWriteCreate(path, mode);
}

/// Closes an owned file handle and invalidates it (safe against double-close).
pub fn close(handle: *Handle) void {
    os_impl.close(handle);
}

/// Reads up to `buf.len` bytes from `handle`. Returns 0 on EOF.
pub fn read(handle: Handle, buf: []u8) !usize {
    return os_impl.read(handle, buf);
}

/// Seeks `handle` to absolute byte `offset` (>= 0) from the start of the file.
pub fn seek(handle: Handle, offset: i64) !u64 {
    return os_impl.seek(handle, offset);
}

/// Writes all bytes in `bytes` to `handle`, looping on partial writes.
pub fn writeAll(handle: Handle, bytes: []const u8) !void {
    return os_impl.writeAll(handle, bytes);
}

/// Returns portable metadata for an open file handle.
pub fn statFd(handle: Handle) !FileStat {
    return os_impl.statFd(handle);
}

/// Returns portable metadata for a path (does not follow final symlink).
pub fn statPath(path: []const u8) !FileStat {
    return os_impl.statPath(path);
}

/// Recursively creates `path` and any missing parent directories.
pub fn createDirAll(path: []const u8) !void {
    return os_impl.createDirAll(path);
}

/// Restricts permissions on `path` to owner-only (`0o700` for dirs, `0o600` for files on POSIX).
pub fn chmodOwnerOnly(path: []const u8, is_dir: bool) !void {
    return os_impl.chmodOwnerOnly(path, is_dir);
}

/// Atomically copies `src_path` to `dst_path` via a sibling temporary file + rename/replace.
pub fn atomicCopyFile(src_path: []const u8, dst_path: []const u8) !void {
    return os_impl.atomicCopyFile(src_path, dst_path);
}

/// Appends `bytes` to `path`, creating it if it does not exist.
pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    return os_impl.appendFile(path, bytes);
}

/// Removes a file or symlink at `path`.
pub fn unlink(path: []const u8) !void {
    return os_impl.unlink(path);
}

/// Renames/replaces `old_path` to `new_path`.
pub fn rename(old_path: []const u8, new_path: []const u8) !void {
    return os_impl.rename(old_path, new_path);
}

/// Lists non-dot entries in directory `path`. Free with `freeDirEntries`.
pub fn readDir(allocator: std.mem.Allocator, path: []const u8) ![]DirEntry {
    return os_impl.readDir(allocator, path);
}

/// Frees a slice of `DirEntry` returned by `readDir`.
pub fn freeDirEntries(allocator: std.mem.Allocator, entries: []DirEntry) void {
    for (entries) |entry| {
        allocator.free(entry.name);
    }
    allocator.free(entries);
}

/// Allocation-free callback-based directory iteration skipping `.` and `..`.
/// Calls `cb(ctx, name, is_dir, is_symlink)` for each entry. Stops early and
/// returns without error if `cb` returns `false`.
pub fn listDir(path: []const u8, cb: DirEntryCallback, ctx: ?*anyopaque) !void {
    return os_impl.listDir(path, cb, ctx);
}
