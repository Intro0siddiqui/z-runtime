//! Linux filesystem backend using architecture-independent syscalls (`openat`,
//! `statx`, `getdents64`, `mkdirat`, `fchmodat`, `unlinkat`, `renameat`).

const std = @import("std");
const linux = std.os.linux;
const safety = @import("../../safety.zig");
const types = @import("../../types.zig");
const process = @import("process.zig");

const FileTag = struct {};

/// Nominal owned Linux file descriptor handle (invalid = -1).
pub const Handle = safety.OwnedHandle(FileTag, i32, -1);

var atomic_tmp_seq: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);

pub const Error = error{
    FileNotFound,
    AccessDenied,
    PathAlreadyExists,
    NotDir,
    IsDir,
    SymLinkLoop,
    NameTooLong,
    NoSpaceLeft,
    ReadOnlyFileSystem,
    BadFileDescriptor,
    InvalidArgument,
    RenameAcrossMountPoints,
    ProcessFdQuotaExceeded,
    OutOfMemory,
    InputOutput,
    BrokenPipe,
    Unexpected,
};

fn mapErrno(err: linux.E) Error {
    return switch (err) {
        .NOENT => error.FileNotFound,
        .ACCES, .PERM => error.AccessDenied,
        .EXIST => error.PathAlreadyExists,
        .NOTDIR => error.NotDir,
        .ISDIR => error.IsDir,
        .LOOP => error.SymLinkLoop,
        .NAMETOOLONG => error.NameTooLong,
        .NOSPC => error.NoSpaceLeft,
        .ROFS => error.ReadOnlyFileSystem,
        .BADF => error.BadFileDescriptor,
        .INVAL => error.InvalidArgument,
        .XDEV => error.RenameAcrossMountPoints,
        .MFILE, .NFILE => error.ProcessFdQuotaExceeded,
        .NOMEM => error.OutOfMemory,
        .IO => error.InputOutput,
        .PIPE => error.BrokenPipe,
        else => error.Unexpected,
    };
}

fn toZPath(path: []const u8) Error!safety.BoundedBuf(4096) {
    return safety.BoundedBuf(4096).fromCStrSlice(path) catch |err| switch (err) {
        error.InvalidInput => error.InvalidArgument,
        error.BufferOverflow => error.NameTooLong,
    };
}

/// Opens an existing file read-only without following a final symlink.
pub fn openReadNoFollow(path: []const u8) Error!Handle {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    while (true) {
        const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => return Handle.fromRaw(@intCast(rc)),
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}

/// Opens or creates a file for writing (truncating existing content).
pub fn openWriteCreate(path: []const u8, mode: u32) Error!Handle {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .TRUNC = true,
        .CLOEXEC = true,
    };
    while (true) {
        const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, @intCast(mode));
        switch (linux.errno(rc)) {
            .SUCCESS => return Handle.fromRaw(@intCast(rc)),
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}

/// Creates a brand-new file exclusively without following symlinks (`O_CREAT | O_EXCL | O_NOFOLLOW`).
fn openWriteCreateExcl(path: []const u8, mode: u32) Error!Handle {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .EXCL = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    while (true) {
        const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, @intCast(mode));
        switch (linux.errno(rc)) {
            .SUCCESS => return Handle.fromRaw(@intCast(rc)),
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}

/// Closes an owned file handle and invalidates it so double-close is impossible.
pub fn close(handle: *Handle) void {
    if (handle.take()) |fd| {
        _ = linux.close(fd);
    }
}

/// Reads up to `buf.len` bytes from `handle`, retrying on `EINTR`. Returns 0 on EOF.
pub fn read(handle: Handle, buf: []u8) Error!usize {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (buf.len == 0) return 0;
    const fd = handle.raw();
    while (true) {
        const rc = linux.read(fd, buf.ptr, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => return rc,
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}

/// Seeks `handle` to absolute byte `offset` (>= 0) from the start of the file.
pub fn seek(handle: Handle, offset: i64) Error!u64 {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (offset < 0) return error.InvalidArgument;
    const rc = linux.lseek(handle.raw(), offset, linux.SEEK.SET);
    switch (linux.errno(rc)) {
        .SUCCESS => return @intCast(rc),
        else => |e| return mapErrno(e),
    }
}

/// Writes all bytes in `bytes` to `handle`, looping on partial writes and `EINTR`.
pub fn writeAll(handle: Handle, bytes: []const u8) Error!void {
    if (!handle.isValid()) return error.BadFileDescriptor;
    const fd = handle.raw();
    var written: usize = 0;
    while (written < bytes.len) {
        const rc = linux.write(fd, bytes[written..].ptr, bytes.len - written);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return error.Unexpected;
                written += rc;
            },
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}

fn statxToFileStat(stx: *const linux.Statx) types.FileStat {
    const file_type = stx.mode & linux.S.IFMT;
    return .{
        .size = stx.size,
        .mode = stx.mode,
        .is_regular = file_type == linux.S.IFREG,
        .is_dir = file_type == linux.S.IFDIR,
        .is_symlink = file_type == linux.S.IFLNK,
    };
}

/// Returns portable metadata for an open file handle using arch-independent `statx`.
pub fn statFd(handle: Handle) Error!types.FileStat {
    if (!handle.isValid()) return error.BadFileDescriptor;
    var stx: linux.Statx = std.mem.zeroes(linux.Statx);
    const rc = linux.statx(
        handle.raw(),
        "",
        linux.AT.EMPTY_PATH,
        linux.STATX.BASIC_STATS,
        &stx,
    );
    switch (linux.errno(rc)) {
        .SUCCESS => return statxToFileStat(&stx),
        else => |e| return mapErrno(e),
    }
}

/// Returns portable metadata for a path without following a final symlink.
pub fn statPath(path: []const u8) Error!types.FileStat {
    const zpath = try toZPath(path);
    var stx: linux.Statx = std.mem.zeroes(linux.Statx);
    const rc = linux.statx(
        linux.AT.FDCWD,
        zpath.sliceZ().ptr,
        linux.AT.SYMLINK_NOFOLLOW,
        linux.STATX.BASIC_STATS,
        &stx,
    );
    switch (linux.errno(rc)) {
        .SUCCESS => return statxToFileStat(&stx),
        else => |e| return mapErrno(e),
    }
}

fn mkdirOne(zpath: [*:0]const u8) Error!void {
    const rc = linux.mkdirat(linux.AT.FDCWD, zpath, 0o755);
    switch (linux.errno(rc)) {
        .SUCCESS, .EXIST => return,
        else => |e| return mapErrno(e),
    }
}

/// Recursively creates `path` and any missing parent directories (`0o755`).
pub fn createDirAll(path: []const u8) Error!void {
    if (path.len == 0) return error.InvalidArgument;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidArgument;

    var cur = safety.BoundedBuf(4096).init();
    var i: usize = 0;

    // Preserve leading '/' for absolute paths.
    if (path[0] == '/') {
        cur.appendByte('/') catch return error.NameTooLong;
        i = 1;
    }

    while (i < path.len) {
        while (i < path.len and path[i] == '/') : (i += 1) {}
        if (i >= path.len) break;

        const start = i;
        while (i < path.len and path[i] != '/') : (i += 1) {}

        if (cur.len > 0 and cur.data[cur.len - 1] != '/') {
            cur.appendByte('/') catch return error.NameTooLong;
        }
        cur.appendSlice(path[start..i]) catch return error.NameTooLong;
        try mkdirOne(cur.sliceZ().ptr);
    }
}

/// Restricts permissions on `path` to owner-only (`0o700` for dirs, `0o600` for files).
pub fn chmodOwnerOnly(path: []const u8, is_dir: bool) Error!void {
    const zpath = try toZPath(path);
    const mode: linux.mode_t = if (is_dir) 0o700 else 0o600;
    const rc = linux.fchmodat(linux.AT.FDCWD, zpath.sliceZ().ptr, mode);
    switch (linux.errno(rc)) {
        .SUCCESS => return,
        else => |e| return mapErrno(e),
    }
}

/// Atomically copies `src_path` to `dst_path` via an exclusively created sibling
/// temp file `<dst>.tmp.<pid>.<tid>.<seq>` + `rename`.
pub fn atomicCopyFile(src_path: []const u8, dst_path: []const u8) Error!void {
    _ = try toZPath(dst_path);
    var src = try openReadNoFollow(src_path);
    defer close(&src);

    const st = try statFd(src);
    const mode: u32 = if ((st.mode & 0o777) != 0) (st.mode & 0o777) else 0o644;

    var tmp_buf = safety.BoundedBuf(4096).init();
    var dst: Handle = Handle.invalid;
    var attempt: usize = 0;
    while (attempt < 16) : (attempt += 1) {
        const seq = atomic_tmp_seq.fetchAdd(1, .monotonic);
        tmp_buf.clear();
        tmp_buf.appendSlice(dst_path) catch return error.NameTooLong;
        var suffix_buf: [64]u8 = undefined;
        const suffix = std.fmt.bufPrint(&suffix_buf, ".tmp.{d}.{d}.{d}", .{
            process.pid(),
            process.tid(),
            seq,
        }) catch return error.Unexpected;
        tmp_buf.appendSlice(suffix) catch return error.NameTooLong;

        dst = openWriteCreateExcl(tmp_buf.slice(), mode) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        break;
    }
    if (!dst.isValid()) return error.PathAlreadyExists;

    const tmp_path = tmp_buf.slice();
    errdefer {
        close(&dst);
        unlink(tmp_path) catch {};
    }

    var copy_buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = try read(src, &copy_buf);
        if (n == 0) break;
        try writeAll(dst, copy_buf[0..n]);
    }

    close(&dst);
    try rename(tmp_path, dst_path);
}

/// Appends `bytes` to `path`, creating it if it does not exist.
pub fn appendFile(path: []const u8, bytes: []const u8) Error!void {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .APPEND = true,
        .CLOEXEC = true,
    };
    var handle: Handle = blk: {
        while (true) {
            const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, 0o644);
            switch (linux.errno(rc)) {
                .SUCCESS => break :blk Handle.fromRaw(@intCast(rc)),
                .INTR => continue,
                else => |e| return mapErrno(e),
            }
        }
    };
    defer close(&handle);
    try writeAll(handle, bytes);
}

/// Removes a file or symlink at `path`.
pub fn unlink(path: []const u8) Error!void {
    const zpath = try toZPath(path);
    const rc = linux.unlinkat(linux.AT.FDCWD, zpath.sliceZ().ptr, 0);
    switch (linux.errno(rc)) {
        .SUCCESS => return,
        else => |e| return mapErrno(e),
    }
}

/// Atomically renames/replaces `old_path` to `new_path`.
pub fn rename(old_path: []const u8, new_path: []const u8) Error!void {
    const old_z = try toZPath(old_path);
    const new_z = try toZPath(new_path);
    const rc = linux.renameat(linux.AT.FDCWD, old_z.sliceZ().ptr, linux.AT.FDCWD, new_z.sliceZ().ptr);
    switch (linux.errno(rc)) {
        .SUCCESS => return,
        else => |e| return mapErrno(e),
    }
}

/// Lists non-dot entries in directory `path` using `getdents64`.
pub fn readDir(allocator: std.mem.Allocator, path: []const u8) (Error || std.mem.Allocator.Error)![]types.DirEntry {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .RDONLY,
        .DIRECTORY = true,
        .CLOEXEC = true,
    };
    const fd: i32 = blk: {
        while (true) {
            const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => break :blk @intCast(rc),
                .INTR => continue,
                else => |e| return mapErrno(e),
            }
        }
    };
    defer _ = linux.close(fd);

    var entries: std.ArrayList(types.DirEntry) = .empty;
    errdefer {
        for (entries.items) |entry| {
            allocator.free(entry.name);
        }
        entries.deinit(allocator);
    }

    var buf: [4096]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const rc = linux.getdents64(fd, &buf, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) break;
                var pos: usize = 0;
                while (pos < rc) {
                    const ent: *align(1) const linux.dirent64 = @ptrCast(&buf[pos]);
                    const reclen: usize = ent.reclen;
                    if (reclen == 0 or pos + reclen > rc) break;

                    const name_offset = @offsetOf(linux.dirent64, "name");
                    const raw_name = buf[pos + name_offset .. pos + reclen];
                    const name = std.mem.sliceTo(raw_name, 0);

                    if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
                        const kind: types.DirEntryKind = switch (ent.type) {
                            linux.DT.REG => .file,
                            linux.DT.DIR => .directory,
                            linux.DT.LNK => .symlink,
                            else => .other,
                        };
                        const owned_name = try allocator.dupe(u8, name);
                        errdefer allocator.free(owned_name);
                        try entries.append(allocator, .{
                            .name = owned_name,
                            .kind = kind,
                        });
                    }
                    pos += reclen;
                }
            },
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }

    return entries.toOwnedSlice(allocator);
}

/// Allocation-free callback-based directory iteration using `getdents64`.
/// Skips `.` and `..`. Stops early without error if `cb` returns `false`.
pub fn listDir(path: []const u8, cb: types.DirEntryCallback, ctx: ?*anyopaque) Error!void {
    const zpath = try toZPath(path);
    const flags: linux.O = .{
        .ACCMODE = .RDONLY,
        .DIRECTORY = true,
        .CLOEXEC = true,
    };
    const fd: i32 = blk: {
        while (true) {
            const rc = linux.openat(linux.AT.FDCWD, zpath.sliceZ().ptr, flags, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => break :blk @intCast(rc),
                .INTR => continue,
                else => |e| return mapErrno(e),
            }
        }
    };
    defer _ = linux.close(fd);

    var entry_buf: [4096]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const rc = linux.getdents64(fd, &entry_buf, entry_buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) break;
                var pos: usize = 0;
                while (pos < rc) {
                    const ent: *align(1) const linux.dirent64 = @ptrCast(&entry_buf[pos]);
                    const reclen: usize = ent.reclen;
                    if (reclen == 0 or pos + reclen > rc) break;

                    const name_offset = @offsetOf(linux.dirent64, "name");
                    const raw_name = entry_buf[pos + name_offset .. pos + reclen];
                    const name = std.mem.sliceTo(raw_name, 0);

                    if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
                        var is_dir: bool = false;
                        var is_symlink: bool = false;
                        switch (ent.type) {
                            linux.DT.DIR => is_dir = true,
                            linux.DT.LNK => is_symlink = true,
                            linux.DT.UNKNOWN => {
                                var stx: linux.Statx = std.mem.zeroes(linux.Statx);
                                const src = linux.statx(
                                    fd,
                                    @ptrCast(raw_name.ptr),
                                    linux.AT.SYMLINK_NOFOLLOW,
                                    linux.STATX.BASIC_STATS,
                                    &stx,
                                );
                                if (linux.errno(src) == .SUCCESS) {
                                    const file_type = stx.mode & linux.S.IFMT;
                                    is_dir = file_type == linux.S.IFDIR;
                                    is_symlink = file_type == linux.S.IFLNK;
                                }
                            },
                            else => {},
                        }
                        if (!cb(ctx, name, is_dir, is_symlink)) return;
                    }
                    pos += reclen;
                }
            },
            .INTR => continue,
            else => |e| return mapErrno(e),
        }
    }
}
