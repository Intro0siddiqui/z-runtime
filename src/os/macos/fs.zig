//! macOS/Darwin filesystem implementation using POSIX/BSD `std.c` APIs.

const std = @import("std");
const safety = @import("../../safety.zig");
const types = @import("../../types.zig");
const process = @import("process.zig");

const FileTag = struct {};

/// Nominal owned POSIX file descriptor handle (`-1` is invalid).
pub const Handle = safety.OwnedHandle(FileTag, i32, -1);

var atomic_tmp_seq: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);

pub const FsError = error{
    BufferOverflow,
    FileNotFound,
    AccessDenied,
    BadFileDescriptor,
    IsDir,
    NotDir,
    PathAlreadyExists,
    SymLinkLoop,
    NameTooLong,
    NoSpaceLeft,
    InvalidPath,
    ReadFailed,
    WriteFailed,
    StatFailed,
    MkdirFailed,
    ChmodFailed,
    UnlinkFailed,
    RenameFailed,
    OpenDirFailed,
    SystemError,
};

fn currentErrno() std.c.E {
    const raw: @typeInfo(std.c.E).@"enum".tag_type = std.math.cast(@typeInfo(std.c.E).@"enum".tag_type, std.c._errno().*) orelse return .INVAL;
    return std.enums.fromInt(std.c.E, raw) orelse .INVAL;
}

fn mapErrno(err: std.c.E, fallback: FsError) FsError {
    return switch (err) {
        .NOENT => error.FileNotFound,
        .ACCES, .PERM => error.AccessDenied,
        .BADF => error.BadFileDescriptor,
        .ISDIR => error.IsDir,
        .NOTDIR => error.NotDir,
        .EXIST => error.PathAlreadyExists,
        .LOOP => error.SymLinkLoop,
        .NAMETOOLONG => error.NameTooLong,
        .NOSPC => error.NoSpaceLeft,
        .INVAL => error.InvalidPath,
        else => fallback,
    };
}

fn toZPath(path: []const u8) FsError!safety.BoundedBuf(4096) {
    return safety.BoundedBuf(4096).fromCStrSlice(path) catch |err| switch (err) {
        error.InvalidInput => error.InvalidPath,
        error.BufferOverflow => error.NameTooLong,
    };
}

/// Opens an existing file read-only without following a final symlink.
pub fn openReadNoFollow(path: []const u8) !Handle {
    const zpath = try toZPath(path);
    const flags: std.c.O = .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    while (true) {
        const fd = std.c.open(zpath.sliceZ().ptr, flags);
        if (fd >= 0) return Handle.fromRaw(fd);
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.SystemError);
    }
}

/// Opens or creates a file for writing (truncating existing content).
pub fn openWriteCreate(path: []const u8, mode: u32) !Handle {
    const zpath = try toZPath(path);
    const flags: std.c.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .TRUNC = true,
        .CLOEXEC = true,
    };
    const c_mode: c_uint = @intCast(mode);
    while (true) {
        const fd = std.c.open(zpath.sliceZ().ptr, flags, c_mode);
        if (fd >= 0) return Handle.fromRaw(fd);
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.SystemError);
    }
}

/// Creates a brand-new file exclusively without following symlinks (`O_CREAT | O_EXCL | O_NOFOLLOW`).
fn openWriteCreateExcl(path: []const u8, mode: u32) !Handle {
    const zpath = try toZPath(path);
    const flags: std.c.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .EXCL = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    const c_mode: c_uint = @intCast(mode);
    while (true) {
        const fd = std.c.open(zpath.sliceZ().ptr, flags, c_mode);
        if (fd >= 0) return Handle.fromRaw(fd);
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.SystemError);
    }
}

/// Closes an owned file handle and invalidates it (safe against double-close).
pub fn close(handle: *Handle) void {
    if (handle.take()) |fd| {
        _ = std.c.close(fd);
    }
}

/// Reads up to `buf.len` bytes from `handle`, retrying on `EINTR`. Returns 0 on EOF.
pub fn read(handle: Handle, buf: []u8) !usize {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (buf.len == 0) return 0;
    const fd = handle.raw();
    while (true) {
        const rc = std.c.read(fd, buf.ptr, buf.len);
        if (rc >= 0) return @intCast(rc);
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.ReadFailed);
    }
}

/// Seeks `handle` to absolute byte `offset` (>= 0) from the start of the file.
pub fn seek(handle: Handle, offset: i64) !u64 {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (offset < 0) return error.InvalidPath;
    const rc = std.c.lseek(handle.raw(), @intCast(offset), std.c.SEEK.SET);
    if (rc < 0) return mapErrno(currentErrno(), error.SystemError);
    return @intCast(rc);
}

/// Writes all bytes in `bytes` to `handle`, looping on partial writes and `EINTR`.
pub fn writeAll(handle: Handle, bytes: []const u8) !void {
    if (!handle.isValid()) return error.BadFileDescriptor;
    const fd = handle.raw();
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = std.c.write(fd, bytes.ptr + written, bytes.len - written);
        if (rc > 0) {
            written += @intCast(rc);
            continue;
        }
        if (rc == 0) return error.WriteFailed;
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.WriteFailed);
    }
}

fn statToFileStat(st: std.c.Stat) types.FileStat {
    const ftype = st.mode & std.c.S.IFMT;
    return .{
        .size = if (st.size < 0) 0 else @intCast(st.size),
        .mode = @intCast(st.mode),
        .is_regular = ftype == std.c.S.IFREG,
        .is_dir = ftype == std.c.S.IFDIR,
        .is_symlink = ftype == std.c.S.IFLNK,
    };
}

/// Returns portable metadata for an open file handle.
pub fn statFd(handle: Handle) !types.FileStat {
    if (!handle.isValid()) return error.BadFileDescriptor;
    var st: std.c.Stat = undefined;
    if (std.c.fstat(handle.raw(), &st) != 0) {
        return mapErrno(currentErrno(), error.StatFailed);
    }
    return statToFileStat(st);
}

/// Returns portable metadata for a path (does not follow final symlink).
pub fn statPath(path: []const u8) !types.FileStat {
    const zpath = try toZPath(path);
    var st: std.c.Stat = undefined;
    if (std.c.fstatat(std.c.AT.FDCWD, zpath.sliceZ().ptr, &st, std.c.AT.SYMLINK_NOFOLLOW) != 0) {
        return mapErrno(currentErrno(), error.StatFailed);
    }
    return statToFileStat(st);
}

/// Recursively creates `path` and any missing parent directories (`0o755`, ignoring `EEXIST`).
pub fn createDirAll(path: []const u8) !void {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) {
        return error.InvalidPath;
    }

    var prefix = safety.BoundedBuf(4096).init();
    var i: usize = 0;
    while (i < path.len) : (i += 1) {
        const ch = path[i];
        try prefix.appendByte(ch);
        if (ch == '/' and i > 0) {
            if (std.c.mkdir(prefix.sliceZ().ptr, 0o755) != 0) {
                const e = currentErrno();
                if (e != .EXIST) return mapErrno(e, error.MkdirFailed);
            }
        }
    }

    if (path[path.len - 1] != '/') {
        if (std.c.mkdir(prefix.sliceZ().ptr, 0o755) != 0) {
            const e = currentErrno();
            if (e != .EXIST) return mapErrno(e, error.MkdirFailed);
        }
    }
}

/// Restricts permissions on `path` to owner-only (`0o700` for dirs, `0o600` for files).
pub fn chmodOwnerOnly(path: []const u8, is_dir: bool) !void {
    const zpath = try toZPath(path);
    const mode: std.c.mode_t = if (is_dir) 0o700 else 0o600;
    if (std.c.chmod(zpath.sliceZ().ptr, mode) != 0) {
        return mapErrno(currentErrno(), error.ChmodFailed);
    }
}

/// Atomically copies `src_path` to `dst_path` via an exclusively created sibling
/// temp file `<dst>.tmp.<pid>.<tid>.<seq>` + `rename`.
pub fn atomicCopyFile(src_path: []const u8, dst_path: []const u8) !void {
    _ = try toZPath(dst_path);
    var src = try openReadNoFollow(src_path);
    defer close(&src);

    var tmp_buf = safety.BoundedBuf(4096).init();
    var dst: Handle = Handle.invalid;
    var attempt: usize = 0;
    while (attempt < 16) : (attempt += 1) {
        const seq = atomic_tmp_seq.fetchAdd(1, .monotonic);
        tmp_buf.clear();
        try tmp_buf.appendSlice(dst_path);
        var suffix_buf: [64]u8 = undefined;
        const suffix = std.fmt.bufPrint(&suffix_buf, ".tmp.{d}.{d}.{d}", .{
            process.pid(),
            process.tid(),
            seq,
        }) catch return error.BufferOverflow;
        try tmp_buf.appendSlice(suffix);

        dst = openWriteCreateExcl(tmp_buf.slice(), 0o600) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        break;
    }
    if (!dst.isValid()) return error.PathAlreadyExists;

    const tmp_path = tmp_buf.slice();
    var dst_closed = false;
    errdefer {
        if (!dst_closed) close(&dst);
        unlink(tmp_path) catch {};
    }

    var copy_buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = try read(src, &copy_buf);
        if (n == 0) break;
        try writeAll(dst, copy_buf[0..n]);
    }

    close(&dst);
    dst_closed = true;

    try rename(tmp_path, dst_path);
}

/// Appends `bytes` to `path`, creating it if it does not exist.
pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    const zpath = try toZPath(path);
    const flags: std.c.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .APPEND = true,
        .CLOEXEC = true,
    };
    const c_mode: c_uint = 0o644;
    var fd: i32 = -1;
    while (true) {
        fd = std.c.open(zpath.sliceZ().ptr, flags, c_mode);
        if (fd >= 0) break;
        const e = currentErrno();
        if (e == .INTR) continue;
        return mapErrno(e, error.SystemError);
    }
    var h = Handle.fromRaw(fd);
    defer close(&h);
    try writeAll(h, bytes);
}

/// Removes a file or symlink at `path`.
pub fn unlink(path: []const u8) !void {
    const zpath = try toZPath(path);
    if (std.c.unlink(zpath.sliceZ().ptr) != 0) {
        return mapErrno(currentErrno(), error.UnlinkFailed);
    }
}

/// Renames/replaces `old_path` to `new_path`.
pub fn rename(old_path: []const u8, new_path: []const u8) !void {
    const zold = try toZPath(old_path);
    const znew = try toZPath(new_path);
    if (std.c.rename(zold.sliceZ().ptr, znew.sliceZ().ptr) != 0) {
        return mapErrno(currentErrno(), error.RenameFailed);
    }
}

/// Lists non-dot entries in directory `path`. Caller frees via `fs.freeDirEntries`.
pub fn readDir(allocator: std.mem.Allocator, path: []const u8) ![]types.DirEntry {
    const zpath = try toZPath(path);
    const dir = std.c.opendir(zpath.sliceZ().ptr) orelse {
        return mapErrno(currentErrno(), error.OpenDirFailed);
    };
    defer _ = std.c.closedir(dir);

    var entries: std.ArrayListUnmanaged(types.DirEntry) = .empty;
    errdefer {
        for (entries.items) |entry| allocator.free(entry.name);
        entries.deinit(allocator);
    }

    while (true) {
        std.c._errno().* = 0;
        const ent = std.c.readdir(dir) orelse {
            const err_num = std.c._errno().*;
            if (err_num != 0) {
                return mapErrno(std.enums.fromInt(std.c.E, @intCast(err_num)) orelse .INVAL, error.ReadFailed);
            }
            break;
        };

        const name_slice: []const u8 = ent.name[0..ent.namlen];
        if (std.mem.eql(u8, name_slice, ".") or std.mem.eql(u8, name_slice, "..")) {
            continue;
        }
        const kind: types.DirEntryKind = switch (ent.type) {
            std.c.DT.REG => .file,
            std.c.DT.DIR => .directory,
            std.c.DT.LNK => .symlink,
            else => .other,
        };
        const name_copy = try allocator.dupe(u8, name_slice);
        errdefer allocator.free(name_copy);
        try entries.append(allocator, .{
            .name = name_copy,
            .kind = kind,
        });
    }

    return entries.toOwnedSlice(allocator);
}

/// Allocation-free callback-based directory iteration using `opendir`/`readdir`.
/// Skips `.` and `..`. Stops early without error if `cb` returns `false`.
pub fn listDir(path: []const u8, cb: types.DirEntryCallback, ctx: ?*anyopaque) !void {
    const zpath = try toZPath(path);
    const dir = std.c.opendir(zpath.sliceZ().ptr) orelse {
        return mapErrno(currentErrno(), error.OpenDirFailed);
    };
    defer _ = std.c.closedir(dir);

    while (true) {
        std.c._errno().* = 0;
        const ent = std.c.readdir(dir) orelse {
            const err_num = std.c._errno().*;
            if (err_num != 0) {
                return mapErrno(currentErrno(), error.ReadFailed);
            }
            break;
        };

        const name_slice: []const u8 = ent.name[0..ent.namlen];
        if (std.mem.eql(u8, name_slice, ".") or std.mem.eql(u8, name_slice, "..")) {
            continue;
        }
        const is_dir = ent.type == std.c.DT.DIR;
        const is_symlink = ent.type == std.c.DT.LNK;
        if (!cb(ctx, name_slice, is_dir, is_symlink)) return;
    }
}
