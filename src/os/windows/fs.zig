//! Windows filesystem backend using Win32 `*W` APIs with stack UTF-16LE conversion.

const std = @import("std");
const windows = std.os.windows;
const safety = @import("../../safety.zig");
const types = @import("../../types.zig");
const process = @import("process.zig");

const FileTag = struct {};

pub const Handle = safety.OwnedHandle(FileTag, windows.HANDLE, windows.INVALID_HANDLE_VALUE);

var atomic_tmp_seq: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);

const GENERIC_READ: u32 = 0x8000_0000;
const GENERIC_WRITE: u32 = 0x4000_0000;
const FILE_APPEND_DATA: u32 = 0x0000_0004;

const FILE_SHARE_READ: u32 = 0x0000_0001;
const FILE_SHARE_WRITE: u32 = 0x0000_0002;
const FILE_SHARE_DELETE: u32 = 0x0000_0004;

const CREATE_NEW: u32 = 1;
const CREATE_ALWAYS: u32 = 2;
const OPEN_EXISTING: u32 = 3;
const OPEN_ALWAYS: u32 = 4;

const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x0000_0010;
const FILE_ATTRIBUTE_NORMAL: u32 = 0x0000_0080;
const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0000_0400;

const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;

const MOVEFILE_REPLACE_EXISTING: u32 = 0x0000_0001;
const MOVEFILE_WRITE_THROUGH: u32 = 0x0000_0008;

const GET_FILEEX_INFO_STANDARD: u32 = 0;

const FileAttributeTagInfo: u32 = 9;
const IO_REPARSE_TAG_MOUNT_POINT: u32 = 0xA000_0003;
const IO_REPARSE_TAG_SYMLINK: u32 = 0xA000_000C;

const ERROR_FILE_NOT_FOUND: u32 = 2;
const ERROR_PATH_NOT_FOUND: u32 = 3;
const ERROR_ACCESS_DENIED: u32 = 5;
const ERROR_NO_MORE_FILES: u32 = 18;
const ERROR_FILE_EXISTS: u32 = 80;
const ERROR_ALREADY_EXISTS: u32 = 183;

const FILETIME = extern struct {
    dwLowDateTime: u32,
    dwHighDateTime: u32,
};

const BY_HANDLE_FILE_INFORMATION = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    dwVolumeSerialNumber: u32,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
    nNumberOfLinks: u32,
    nFileIndexHigh: u32,
    nFileIndexLow: u32,
};

const FILE_ATTRIBUTE_TAG_INFO = extern struct {
    FileAttributes: u32,
    ReparseTag: u32,
};

const WIN32_FILE_ATTRIBUTE_DATA = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
};

const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
    dwReserved0: u32,
    dwReserved1: u32,
    cFileName: [260]u16,
    cAlternateFileName: [14]u16,
};

extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?windows.HANDLE,
) callconv(.winapi) windows.HANDLE;
extern "kernel32" fn ReadFile(
    hFile: windows.HANDLE,
    lpBuffer: [*]u8,
    nNumberOfBytesToRead: u32,
    lpNumberOfBytesRead: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) c_int;
const FILE_BEGIN: u32 = 0;

extern "kernel32" fn WriteFile(
    hFile: windows.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) c_int;
extern "kernel32" fn SetFilePointerEx(
    hFile: windows.HANDLE,
    liDistanceToMove: i64,
    lpNewFilePointer: ?*i64,
    dwMoveMethod: u32,
) callconv(.winapi) c_int;
extern "kernel32" fn GetFileInformationByHandle(
    hFile: windows.HANDLE,
    lpFileInformation: *BY_HANDLE_FILE_INFORMATION,
) callconv(.winapi) c_int;
extern "kernel32" fn GetFileInformationByHandleEx(
    hFile: windows.HANDLE,
    FileInformationClass: u32,
    lpFileInformation: *anyopaque,
    dwBufferSize: u32,
) callconv(.winapi) c_int;
extern "kernel32" fn GetFileAttributesExW(
    lpFileName: [*:0]const u16,
    fInfoLevelId: u32,
    lpFileInformation: *WIN32_FILE_ATTRIBUTE_DATA,
) callconv(.winapi) c_int;
extern "kernel32" fn CreateDirectoryW(
    lpPathName: [*:0]const u16,
    lpSecurityAttributes: ?*anyopaque,
) callconv(.winapi) c_int;
extern "kernel32" fn DeleteFileW(lpFileName: [*:0]const u16) callconv(.winapi) c_int;
extern "kernel32" fn MoveFileExW(
    lpExistingFileName: [*:0]const u16,
    lpNewFileName: [*:0]const u16,
    dwFlags: u32,
) callconv(.winapi) c_int;
extern "kernel32" fn FindFirstFileW(
    lpFileName: [*:0]const u16,
    lpFindFileData: *WIN32_FIND_DATAW,
) callconv(.winapi) windows.HANDLE;
extern "kernel32" fn FindNextFileW(
    hFindFile: windows.HANDLE,
    lpFindFileData: *WIN32_FIND_DATAW,
) callconv(.winapi) c_int;
extern "kernel32" fn FindClose(hFindFile: windows.HANDLE) callconv(.winapi) c_int;

fn validatePath(input: []const u8) !void {
    if (input.len == 0 or std.mem.indexOfScalar(u8, input, 0) != null) {
        return error.InvalidPath;
    }
}

/// Zero-heap UTF-8 to NUL-terminated UTF-16LE conversion into a caller-provided stack buffer.
/// Rejects empty paths and embedded NUL bytes (`0x00`).
fn utf8ToUtf16LeZ(buf: *[512]u16, input: []const u8) ![:0]const u16 {
    try validatePath(input);
    if (input.len >= buf.len) return error.NameTooLong;
    const len = try std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], input);
    buf[len] = 0;
    return buf[0..len :0];
}

fn mapWinError(err_code: u32) anyerror {
    return switch (err_code) {
        ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND => error.FileNotFound,
        ERROR_ACCESS_DENIED => error.AccessDenied,
        ERROR_ALREADY_EXISTS, ERROR_FILE_EXISTS => error.PathAlreadyExists,
        else => error.Unexpected,
    };
}

fn statFromAttributes(attrs: u32, size_high: u32, size_low: u32) types.FileStat {
    const size: u64 = (@as(u64, size_high) << 32) | @as(u64, size_low);
    const is_dir = (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
    const is_symlink = (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
    const is_regular = !is_dir and !is_symlink;
    return .{
        .size = size,
        .mode = attrs,
        .is_regular = is_regular,
        .is_dir = is_dir,
        .is_symlink = is_symlink,
    };
}

/// Opens an existing file read-only without following a final symlink or mount point.
/// Allows non-symlink reparse points such as OneDrive/Cloud Files placeholders.
pub fn openReadNoFollow(path: []const u8) !Handle {
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    const raw = CreateFileW(
        path_w.ptr,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        null,
        OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT,
        null,
    );
    if (raw == windows.INVALID_HANDLE_VALUE) {
        return mapWinError(GetLastError());
    }

    var info: BY_HANDLE_FILE_INFORMATION = undefined;
    if (GetFileInformationByHandle(raw, &info) == 0) {
        const err = GetLastError();
        windows.CloseHandle(raw);
        return mapWinError(err);
    }

    if ((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
        var tag_info: FILE_ATTRIBUTE_TAG_INFO = undefined;
        if (GetFileInformationByHandleEx(
            raw,
            FileAttributeTagInfo,
            &tag_info,
            @sizeOf(FILE_ATTRIBUTE_TAG_INFO),
        ) == 0) {
            const err = GetLastError();
            windows.CloseHandle(raw);
            return mapWinError(err);
        }
        if (tag_info.ReparseTag == IO_REPARSE_TAG_SYMLINK or
            tag_info.ReparseTag == IO_REPARSE_TAG_MOUNT_POINT)
        {
            windows.CloseHandle(raw);
            return error.IsSymlink;
        }
    }

    return Handle.fromRaw(raw);
}

/// Opens or creates a file for writing (truncating existing content).
pub fn openWriteCreate(path: []const u8, mode: u32) !Handle {
    _ = mode;
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    const raw = CreateFileW(
        path_w.ptr,
        GENERIC_WRITE,
        FILE_SHARE_READ,
        null,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (raw == windows.INVALID_HANDLE_VALUE) {
        return mapWinError(GetLastError());
    }
    return Handle.fromRaw(raw);
}

/// Creates a brand-new file exclusively (`CREATE_NEW`), failing if it already exists.
fn openWriteCreateExcl(path: []const u8) !Handle {
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    const raw = CreateFileW(
        path_w.ptr,
        GENERIC_WRITE,
        FILE_SHARE_READ,
        null,
        CREATE_NEW,
        FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (raw == windows.INVALID_HANDLE_VALUE) {
        return mapWinError(GetLastError());
    }
    return Handle.fromRaw(raw);
}

/// Closes an owned file handle and invalidates it.
pub fn close(handle: *Handle) void {
    if (handle.take()) |raw| {
        windows.CloseHandle(raw);
    }
}

/// Reads up to `buf.len` bytes from `handle`. Returns 0 on EOF.
pub fn read(handle: Handle, buf: []u8) !usize {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (buf.len == 0) return 0;
    const to_read: u32 = @intCast(@min(buf.len, std.math.maxInt(u32)));
    var bytes_read: u32 = 0;
    if (ReadFile(handle.raw(), buf.ptr, to_read, &bytes_read, null) == 0) {
        return mapWinError(GetLastError());
    }
    return @as(usize, bytes_read);
}

/// Seeks `handle` to absolute byte `offset` (>= 0) from the start of the file.
pub fn seek(handle: Handle, offset: i64) !u64 {
    if (!handle.isValid()) return error.BadFileDescriptor;
    if (offset < 0) return error.InvalidPath;
    var new_pos: i64 = 0;
    if (SetFilePointerEx(handle.raw(), offset, &new_pos, FILE_BEGIN) == 0) {
        return mapWinError(GetLastError());
    }
    if (new_pos < 0) return error.Unexpected;
    return @intCast(new_pos);
}

/// Writes all bytes in `bytes` to `handle`, looping on partial writes.
pub fn writeAll(handle: Handle, bytes: []const u8) !void {
    if (!handle.isValid()) return error.BadFileDescriptor;
    var offset: usize = 0;
    while (offset < bytes.len) {
        const remaining = bytes[offset..];
        const to_write: u32 = @intCast(@min(remaining.len, std.math.maxInt(u32)));
        var written: u32 = 0;
        if (WriteFile(handle.raw(), remaining.ptr, to_write, &written, null) == 0) {
            return mapWinError(GetLastError());
        }
        if (written == 0) return error.WriteZero;
        offset += @as(usize, written);
    }
}

/// Returns portable metadata for an open file handle.
pub fn statFd(handle: Handle) !types.FileStat {
    if (!handle.isValid()) return error.BadFileDescriptor;
    var info: BY_HANDLE_FILE_INFORMATION = undefined;
    if (GetFileInformationByHandle(handle.raw(), &info) == 0) {
        return mapWinError(GetLastError());
    }
    return statFromAttributes(info.dwFileAttributes, info.nFileSizeHigh, info.nFileSizeLow);
}

/// Returns portable metadata for a path.
pub fn statPath(path: []const u8) !types.FileStat {
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    var data: WIN32_FILE_ATTRIBUTE_DATA = undefined;
    if (GetFileAttributesExW(path_w.ptr, GET_FILEEX_INFO_STANDARD, &data) == 0) {
        return mapWinError(GetLastError());
    }
    return statFromAttributes(data.dwFileAttributes, data.nFileSizeHigh, data.nFileSizeLow);
}

fn createSingleDir(path: []const u8) !void {
    if (path.len == 0) return;
    // Skip bare drive prefixes like "C:" or "C:\"
    if (path.len == 2 and path[1] == ':') return;
    if (path.len == 3 and path[1] == ':' and (path[2] == '\\' or path[2] == '/')) return;

    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);
    if (CreateDirectoryW(path_w.ptr, null) == 0) {
        const err = GetLastError();
        if (err == ERROR_ALREADY_EXISTS) return;
        return mapWinError(err);
    }
}

/// Recursively creates `path` and any missing parent directories.
pub fn createDirAll(path: []const u8) !void {
    try validatePath(path);

    var start: usize = 0;
    if (path.len >= 2 and path[1] == ':') {
        start = 2;
        if (start < path.len and (path[start] == '\\' or path[start] == '/')) {
            start += 1;
        }
    } else if (path.len >= 2 and (path[0] == '\\' or path[0] == '/') and (path[1] == '\\' or path[1] == '/')) {
        // UNC path \\server\share\...
        start = 2;
        var sep_count: usize = 0;
        while (start < path.len and sep_count < 2) : (start += 1) {
            if (path[start] == '\\' or path[start] == '/') {
                sep_count += 1;
            }
        }
    } else if (path[0] == '\\' or path[0] == '/') {
        start = 1;
    }

    var i: usize = start;
    while (i < path.len) : (i += 1) {
        if (path[i] == '\\' or path[i] == '/') {
            if (i > start) {
                try createSingleDir(path[0..i]);
            }
        }
    }
    try createSingleDir(path);
}

/// Restricts permissions to owner-only (no-op / best-effort on Windows).
pub fn chmodOwnerOnly(path: []const u8, is_dir: bool) !void {
    try validatePath(path);
    _ = is_dir;
}

/// Atomically copies `src_path` to `dst_path` via an exclusively created sibling
/// temp file `<dst>.tmp.<pid>.<tid>.<seq>` + `MoveFileExW`.
pub fn atomicCopyFile(src_path: []const u8, dst_path: []const u8) !void {
    try validatePath(dst_path);
    var src = try openReadNoFollow(src_path);
    defer close(&src);

    var tmp_buf = safety.BoundedBuf(512).init();
    var dst_tmp: Handle = Handle.invalid;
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

        dst_tmp = openWriteCreateExcl(tmp_buf.slice()) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        break;
    }
    if (!dst_tmp.isValid()) return error.PathAlreadyExists;

    const tmp_path = tmp_buf.slice();
    errdefer {
        close(&dst_tmp);
        unlink(tmp_path) catch {};
    }

    var copy_buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = try read(src, &copy_buf);
        if (n == 0) break;
        try writeAll(dst_tmp, copy_buf[0..n]);
    }

    // Must close the temp handle on Windows before replacing the destination.
    close(&dst_tmp);

    var tmp_w_buf: [512]u16 = undefined;
    var dst_w_buf: [512]u16 = undefined;
    const tmp_w = try utf8ToUtf16LeZ(&tmp_w_buf, tmp_path);
    const dst_w = try utf8ToUtf16LeZ(&dst_w_buf, dst_path);

    if (MoveFileExW(tmp_w.ptr, dst_w.ptr, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) == 0) {
        const err = GetLastError();
        unlink(tmp_path) catch {};
        return mapWinError(err);
    }
}

/// Appends `bytes` to `path`, creating it if it does not exist.
pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    const raw = CreateFileW(
        path_w.ptr,
        FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        null,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (raw == windows.INVALID_HANDLE_VALUE) {
        return mapWinError(GetLastError());
    }
    var h = Handle.fromRaw(raw);
    defer close(&h);

    try writeAll(h, bytes);
}

/// Removes a file at `path`.
pub fn unlink(path: []const u8) !void {
    var path_buf: [512]u16 = undefined;
    const path_w = try utf8ToUtf16LeZ(&path_buf, path);

    if (DeleteFileW(path_w.ptr) == 0) {
        return mapWinError(GetLastError());
    }
}

/// Renames/replaces `old_path` to `new_path`.
pub fn rename(old_path: []const u8, new_path: []const u8) !void {
    var old_buf: [512]u16 = undefined;
    var new_buf: [512]u16 = undefined;
    const old_w = try utf8ToUtf16LeZ(&old_buf, old_path);
    const new_w = try utf8ToUtf16LeZ(&new_buf, new_path);

    if (MoveFileExW(old_w.ptr, new_w.ptr, MOVEFILE_REPLACE_EXISTING) == 0) {
        return mapWinError(GetLastError());
    }
}

/// Lists non-dot entries in directory `path`.
pub fn readDir(allocator: std.mem.Allocator, path: []const u8) ![]types.DirEntry {
    try validatePath(path);

    var pattern_buf = safety.BoundedBuf(512).init();
    try pattern_buf.appendSlice(path);
    if (path[path.len - 1] != '\\' and path[path.len - 1] != '/') {
        try pattern_buf.appendByte('\\');
    }
    try pattern_buf.appendByte('*');

    var pattern_w_buf: [512]u16 = undefined;
    const pattern_w = try utf8ToUtf16LeZ(&pattern_w_buf, pattern_buf.slice());

    var find_data: WIN32_FIND_DATAW = undefined;
    const find_handle = FindFirstFileW(pattern_w.ptr, &find_data);
    if (find_handle == windows.INVALID_HANDLE_VALUE) {
        const err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND or err == ERROR_NO_MORE_FILES) {
            return allocator.alloc(types.DirEntry, 0);
        }
        return mapWinError(err);
    }
    defer _ = FindClose(find_handle);

    var entries: std.ArrayList(types.DirEntry) = .empty;
    errdefer {
        for (entries.items) |entry| {
            allocator.free(entry.name);
        }
        entries.deinit(allocator);
    }

    while (true) {
        const name_w = std.mem.sliceTo(&find_data.cFileName, 0);
        const is_dot = (name_w.len == 1 and name_w[0] == '.') or
            (name_w.len == 2 and name_w[0] == '.' and name_w[1] == '.');
        if (!is_dot) {
            const name_utf8 = try std.unicode.utf16LeToUtf8Alloc(allocator, name_w);
            errdefer allocator.free(name_utf8);

            const kind: types.DirEntryKind = if ((find_data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0)
                .symlink
            else if ((find_data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0)
                .directory
            else
                .file;

            try entries.append(allocator, .{
                .name = name_utf8,
                .kind = kind,
            });
        }

        if (FindNextFileW(find_handle, &find_data) == 0) {
            const err = GetLastError();
            if (err == ERROR_NO_MORE_FILES) break;
            return mapWinError(err);
        }
    }

    return entries.toOwnedSlice(allocator);
}

/// Allocation-free callback-based directory iteration using `FindFirstFileW`/`FindNextFileW`.
/// Explicitly validates path existence and directory type via `statPath` first so
/// missing paths, non-directories, and permission errors are never masked as empty dirs.
/// Skips `.` and `..`. Stops early without error if `cb` returns `false`.
pub fn listDir(path: []const u8, cb: types.DirEntryCallback, ctx: ?*anyopaque) !void {
    const st = try statPath(path);
    if (!st.is_dir) return error.NotDir;

    var pattern_buf = safety.BoundedBuf(512).init();
    try pattern_buf.appendSlice(path);
    if (path[path.len - 1] != '\\' and path[path.len - 1] != '/') {
        try pattern_buf.appendByte('\\');
    }
    try pattern_buf.appendByte('*');

    var pattern_w_buf: [512]u16 = undefined;
    const pattern_w = try utf8ToUtf16LeZ(&pattern_w_buf, pattern_buf.slice());

    var find_data: WIN32_FIND_DATAW = undefined;
    const find_handle = FindFirstFileW(pattern_w.ptr, &find_data);
    if (find_handle == windows.INVALID_HANDLE_VALUE) {
        const err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND or err == ERROR_NO_MORE_FILES) {
            return;
        }
        return mapWinError(err);
    }
    defer _ = FindClose(find_handle);

    // Max 260 UTF-16 code units encodes to at most 260 * 3 (BMP) or 130 * 4 (surrogates) bytes.
    var name_utf8_buf: [1040]u8 = undefined;
    while (true) {
        const name_w = std.mem.sliceTo(&find_data.cFileName, 0);
        const is_dot = (name_w.len == 1 and name_w[0] == '.') or
            (name_w.len == 2 and name_w[0] == '.' and name_w[1] == '.');
        if (!is_dot) {
            const utf8_len = try std.unicode.utf16LeToUtf8(&name_utf8_buf, name_w);
            const name_utf8 = name_utf8_buf[0..utf8_len];

            const is_symlink = (find_data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
            const is_dir = !is_symlink and (find_data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
            if (!cb(ctx, name_utf8, is_dir, is_symlink)) return;
        }

        if (FindNextFileW(find_handle, &find_data) == 0) {
            const err = GetLastError();
            if (err == ERROR_NO_MORE_FILES) break;
            return mapWinError(err);
        }
    }
}
