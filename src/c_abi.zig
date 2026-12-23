//! z-runtime C-ABI Layer (`zrt_*` + backwards-compatible `zr_*` event loop exports)
//!
//! Strictly verified by `safety.verifyModule`:
//! - Zero raw C pointers (`[*c]T`) in any public or exported signature.
//! - Zero panics or `unreachable` on invalid caller inputs (null pointers,
//!   zero lengths, invalid bitmasks, unaligned pointers, bad handles).
//! - Every fallible function catches all Zig errors and maps them to a stable
//!   `ZrtStatus` (`i32`) code.
//! - Caller-buffer string convention: writes exact UTF-8 byte length (excluding
//!   NUL) to `out_len` (if non-null), NUL-terminates `out_buf` when
//!   `out_cap > len`, and returns `ZRT_ERR_BUFFER_TOO_SMALL` when
//!   `out_buf == null` or `out_cap <= len`.

const std = @import("std");
const builtin = @import("builtin");

const safety = @import("safety.zig");
const types = @import("types.zig");
const clock = @import("clock.zig");
const loop_mod = @import("loop.zig");
const time_mod = @import("time.zig");
const process_mod = @import("process.zig");
const env_mod = @import("env.zig");
const dirs_mod = @import("dirs.zig");
const dynlib_mod = @import("dynlib.zig");
const mem_mod = @import("mem.zig");
const fs_mod = @import("fs.zig");
const signal_mod = @import("signal.zig");
const input_mod = @import("input.zig");
const font_cache_mod = @import("font_cache.zig");
const log_mod = @import("log.zig");
const dialog_mod = @import("dialog.zig");

// ============================================================================
// ABI Version, Status Codes, Protection Flags, and FFI Types
// ============================================================================

pub const ZRT_ABI_VERSION: u32 = 1;

pub const ZrtStatus = enum(i32) {
    ok = 0,
    invalid_arg = -1,
    buffer_too_small = -2,
    not_found = -3,
    access_denied = -4,
    already_exists = -5,
    is_symlink = -6,
    bad_handle = -7,
    out_of_memory = -8,
    unsupported = -9,
    io = -10,
};

pub const ZRT_PROT_NONE: u32 = 0;
pub const ZRT_PROT_READ: u32 = 1;
pub const ZRT_PROT_WRITE: u32 = 2;
pub const ZRT_PROT_EXEC: u32 = 4;

pub const ZrtFile = opaque {};
pub const ZrtDynLib = opaque {};

pub const ZrtFileStat = extern struct {
    size: u64 = 0,
    is_regular: u8 = 0,
    is_dir: u8 = 0,
    is_symlink: u8 = 0,
    _reserved: [5]u8 = .{ 0, 0, 0, 0, 0 },
};

pub const ZRT_EXIT_EXITED: u8 = 0;
pub const ZRT_EXIT_SIGNALED: u8 = 1;
pub const ZRT_EXIT_UNKNOWN: u8 = 2;

pub const ZRT_PIPE_PENDING: u8 = 0;
pub const ZRT_PIPE_READY: u8 = 1;
pub const ZRT_PIPE_EOF: u8 = 2;

pub const ZrtExitStatus = extern struct {
    kind: u8 = 0,
    _pad: [3]u8 = .{ 0, 0, 0 },
    code: i32 = 0,
};

// Backwards-compatible event loop C-ABI types.
pub const ZrLoop = opaque {};
pub const ZrReadyEvent = loop_mod.ReadyEvent;
pub const ZrTimerCallback = loop_mod.TimerCallback;

comptime {
    safety.assertPod(ZrtStatus);
    safety.assertFfiSize(ZrtStatus, 4);
    safety.assertPod(ZrtFileStat);
    safety.assertFfiSize(ZrtFileStat, 16);
    safety.assertPod(ZrtExitStatus);
    safety.assertFfiSize(ZrtExitStatus, 8);
}

// ============================================================================
// Internal Helpers (Zero-Panic Validation, Error Mapping, Opaque Boxing)
// ============================================================================

const c_alloc = if (builtin.link_libc) std.heap.c_allocator else std.heap.page_allocator;

const FileBox = struct {
    handle: fs_mod.Handle,
};

const DynLibBox = struct {
    lib: dynlib_mod.Library,
};

fn asFileBox(ptr: ?*ZrtFile) ?*FileBox {
    const p = ptr orelse return null;
    if (@intFromPtr(p) % @alignOf(FileBox) != 0) return null;
    return @ptrCast(@alignCast(p));
}

fn asDynLibBox(ptr: ?*ZrtDynLib) ?*DynLibBox {
    const p = ptr orelse return null;
    if (@intFromPtr(p) % @alignOf(DynLibBox) != 0) return null;
    return @ptrCast(@alignCast(p));
}

fn asLoop(ptr: ?*ZrLoop) ?*loop_mod.Loop {
    const p = ptr orelse return null;
    if (@intFromPtr(p) % @alignOf(loop_mod.Loop) != 0) return null;
    return @ptrCast(@alignCast(p));
}

fn requiredSlice(ptr: ?[*]const u8, len: usize) ?[]const u8 {
    if (len == 0) return null;
    const p = ptr orelse return null;
    return p[0..len];
}

fn optionalSlice(ptr: ?[*]const u8, len: usize) ?[]const u8 {
    if (len == 0) return &[_]u8{};
    const p = ptr orelse return null;
    return p[0..len];
}

fn writeOutString(src: []const u8, out_buf: ?[*]u8, out_cap: usize, out_len: ?*usize) i32 {
    if (out_len) |len_ptr| {
        len_ptr.* = src.len;
    }
    const buf = out_buf orelse return @backingInt(ZrtStatus.buffer_too_small);
    if (out_cap <= src.len) {
        return @backingInt(ZrtStatus.buffer_too_small);
    }
    if (src.len > 0) {
        @memcpy(buf[0..src.len], src);
    }
    buf[src.len] = 0;
    return @backingInt(ZrtStatus.ok);
}

fn mapError(err: anyerror) i32 {
    const status: ZrtStatus = switch (err) {
        error.InvalidArgument,
        error.InvalidInput,
        error.InvalidUtf8,
        error.InvalidUri,
        error.InvalidPercentEncoding,
        error.EmbeddedNul,
        error.InvalidKey,
        error.InvalidValue,
        error.InvalidPath,
        error.InvalidLength,
        error.InvalidAlignment,
        error.KeyTooLong,
        error.ValueTooLong,
        error.NameTooLong,
        error.PathTooLong,
        error.NotDir,
        error.IsDir,
        => .invalid_arg,

        error.BufferOverflow => .buffer_too_small,

        error.FileNotFound,
        error.HomeNotFound,
        error.HomeDirNotFound,
        error.EnvironmentVariableNotFound,
        error.LibraryLoadFailed,
        error.LoadLibraryFailed,
        => .not_found,

        error.AccessDenied,
        error.ReadOnlyFileSystem,
        => .access_denied,

        error.PathAlreadyExists => .already_exists,

        error.SymLinkLoop,
        error.IsSymlink,
        => .is_symlink,

        error.BadFileDescriptor,
        error.InvalidStdHandle,
        => .bad_handle,

        error.OutOfMemory => .out_of_memory,

        error.Unsupported => .unsupported,

        else => .io,
    };
    return @backingInt(status);
}

fn toZrtFileStat(st: types.FileStat) ZrtFileStat {
    return .{
        .size = st.size,
        .is_regular = if (st.is_regular) 1 else 0,
        .is_dir = if (st.is_dir) 1 else 0,
        .is_symlink = if (st.is_symlink) 1 else 0,
        ._reserved = .{ 0, 0, 0, 0, 0 },
    };
}

// ============================================================================
// ABI Version
// ============================================================================

pub export fn zrt_abi_version() callconv(.c) u32 {
    return ZRT_ABI_VERSION;
}

// ============================================================================
// Time
// ============================================================================

pub export fn zrt_time_monotonic_ns() callconv(.c) u64 {
    return time_mod.monotonicNs();
}

pub export fn zrt_time_realtime_secs() callconv(.c) u64 {
    return time_mod.realtimeSecs();
}

pub export fn zrt_time_sleep_ns(ns: u64) callconv(.c) void {
    time_mod.sleepNs(ns);
}

// ============================================================================
// Process
// ============================================================================

pub export fn zrt_process_pid() callconv(.c) u32 {
    return process_mod.pid();
}

pub export fn zrt_process_tid() callconv(.c) u64 {
    return process_mod.tid();
}

pub export fn zrt_process_uid_or_user_tag(
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    var stack_buf: [256]u8 = undefined;
    const tag = process_mod.uidOrUserTag(&stack_buf);
    return writeOutString(tag, out_buf, out_cap, out_len);
}

pub export fn zrt_process_write_stdout(ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const bytes = optionalSlice(ptr, len) orelse return @backingInt(ZrtStatus.invalid_arg);
    if (bytes.len == 0) return @backingInt(ZrtStatus.ok);
    process_mod.writeStdout(bytes) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_process_write_stderr(ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const bytes = optionalSlice(ptr, len) orelse return @backingInt(ZrtStatus.invalid_arg);
    if (bytes.len == 0) return @backingInt(ZrtStatus.ok);
    process_mod.writeStderr(bytes) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_process_poll_read_pipe(
    raw_handle: i64,
    out_buf: ?[*]u8,
    out_cap: usize,
    timeout_ms: i32,
    out_state: ?*u8,
    out_read: ?*usize,
) callconv(.c) i32 {
    const state_ptr = out_state orelse return @backingInt(ZrtStatus.invalid_arg);
    const read_ptr = out_read orelse return @backingInt(ZrtStatus.invalid_arg);
    state_ptr.* = ZRT_PIPE_PENDING;
    read_ptr.* = 0;

    if (timeout_ms < 0 or out_cap == 0) return @backingInt(ZrtStatus.invalid_arg);
    const buf = out_buf orelse return @backingInt(ZrtStatus.invalid_arg);

    const res = process_mod.pollReadPipe(raw_handle, buf[0..out_cap], timeout_ms) catch |err| return mapError(err);
    state_ptr.* = @backingInt(res.state);
    read_ptr.* = res.bytes_read;
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_process_poll_exit_pipe(
    raw_handle: i64,
    timeout_ms: i32,
    out_ready: ?*bool,
    out_status: ?*ZrtExitStatus,
) callconv(.c) i32 {
    const ready_ptr = out_ready orelse return @backingInt(ZrtStatus.invalid_arg);
    const status_ptr = out_status orelse return @backingInt(ZrtStatus.invalid_arg);
    ready_ptr.* = false;
    status_ptr.* = .{};

    if (timeout_ms < 0) return @backingInt(ZrtStatus.invalid_arg);

    const maybe_status = process_mod.pollChildExitPipe(raw_handle, timeout_ms) catch |err| return mapError(err);
    if (maybe_status) |st| {
        ready_ptr.* = true;
        status_ptr.* = .{
            .kind = @backingInt(st.kind),
            ._pad = .{ 0, 0, 0 },
            .code = st.code,
        };
    }
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_process_decode_wait_status(
    raw_status: i32,
    out_status: ?*ZrtExitStatus,
) callconv(.c) i32 {
    const status_ptr = out_status orelse return @backingInt(ZrtStatus.invalid_arg);
    const decoded = types.ExitStatus.decodePosixWaitStatus(raw_status);
    status_ptr.* = .{
        .kind = @backingInt(decoded.kind),
        ._pad = .{ 0, 0, 0 },
        .code = decoded.code,
    };
    return @backingInt(ZrtStatus.ok);
}

// ============================================================================
// Environment Variables
// ============================================================================

pub export fn zrt_env_get(
    key_ptr: ?[*]const u8,
    key_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const key = requiredSlice(key_ptr, key_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const maybe_val = env_mod.get(c_alloc, key) catch |err| return mapError(err);
    const val = maybe_val orelse {
        if (out_len) |lp| lp.* = 0;
        return @backingInt(ZrtStatus.not_found);
    };
    defer c_alloc.free(val);
    return writeOutString(val, out_buf, out_cap, out_len);
}

pub export fn zrt_env_get_non_empty(
    key_ptr: ?[*]const u8,
    key_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const key = requiredSlice(key_ptr, key_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const maybe_val = env_mod.getNonEmpty(c_alloc, key) catch |err| return mapError(err);
    const val = maybe_val orelse {
        if (out_len) |lp| lp.* = 0;
        return @backingInt(ZrtStatus.not_found);
    };
    defer c_alloc.free(val);
    return writeOutString(val, out_buf, out_cap, out_len);
}

pub export fn zrt_env_is_truthy(key_ptr: ?[*]const u8, key_len: usize) callconv(.c) bool {
    const key = requiredSlice(key_ptr, key_len) orelse return false;
    return env_mod.isTruthy(key);
}

pub export fn zrt_env_set(
    key_ptr: ?[*]const u8,
    key_len: usize,
    val_ptr: ?[*]const u8,
    val_len: usize,
) callconv(.c) i32 {
    const key = requiredSlice(key_ptr, key_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const val = optionalSlice(val_ptr, val_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    env_mod.set(key, val) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_env_unset(key_ptr: ?[*]const u8, key_len: usize) callconv(.c) i32 {
    const key = requiredSlice(key_ptr, key_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    env_mod.unset(key) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

// ============================================================================
// Standard Directories
// ============================================================================

pub export fn zrt_dirs_profile(
    app_ptr: ?[*]const u8,
    app_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const app = requiredSlice(app_ptr, app_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const path = dirs_mod.profileDir(c_alloc, app) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

pub export fn zrt_dirs_cache(
    app_ptr: ?[*]const u8,
    app_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const app = requiredSlice(app_ptr, app_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const path = dirs_mod.cacheDir(c_alloc, app) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

pub export fn zrt_dirs_data(
    app_ptr: ?[*]const u8,
    app_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const app = requiredSlice(app_ptr, app_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const path = dirs_mod.dataDir(c_alloc, app) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

pub export fn zrt_dirs_downloads(
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const path = dirs_mod.downloadsDir(c_alloc) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

pub export fn zrt_dirs_temp(
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const path = dirs_mod.tempDir(c_alloc) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

pub export fn zrt_dirs_current(
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const path = dirs_mod.currentDir(c_alloc) catch |err| return mapError(err);
    defer c_alloc.free(path);
    return writeOutString(path, out_buf, out_cap, out_len);
}

// ============================================================================
// Dynamic Library Loading
// ============================================================================

pub export fn zrt_dynlib_shared_ext(
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    return writeOutString(dynlib_mod.sharedLibExt(), out_buf, out_cap, out_len);
}

pub export fn zrt_dynlib_open(
    path_ptr: ?[*]const u8,
    path_len: usize,
    out_lib: ?*?*ZrtDynLib,
) callconv(.c) i32 {
    const out = out_lib orelse return @backingInt(ZrtStatus.invalid_arg);
    out.* = null;
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);

    var lib = dynlib_mod.Library.open(path) catch |err| return mapError(err);
    const box = c_alloc.create(DynLibBox) catch {
        lib.close();
        return @backingInt(ZrtStatus.out_of_memory);
    };
    box.* = .{ .lib = lib };
    out.* = @ptrCast(box);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_dynlib_close(lib: ?*ZrtDynLib) callconv(.c) void {
    const box = asDynLibBox(lib) orelse return;
    box.lib.close();
    c_alloc.destroy(box);
}

pub export fn zrt_dynlib_lookup(
    lib: ?*ZrtDynLib,
    sym_ptr: ?[*]const u8,
    sym_len: usize,
) callconv(.c) ?*anyopaque {
    const box = asDynLibBox(lib) orelse return null;
    const sym = requiredSlice(sym_ptr, sym_len) orelse return null;
    return box.lib.lookup(*anyopaque, sym);
}

pub export fn zrt_dynlib_lookup_global(
    sym_ptr: ?[*]const u8,
    sym_len: usize,
) callconv(.c) ?*anyopaque {
    const sym = requiredSlice(sym_ptr, sym_len) orelse return null;
    return dynlib_mod.lookupProcessGlobal(*anyopaque, sym);
}

// ============================================================================
// Virtual Memory
// ============================================================================

pub export fn zrt_mem_page_size() callconv(.c) usize {
    return mem_mod.pageSize();
}

pub export fn zrt_mem_protect(
    ptr: ?*anyopaque,
    len: usize,
    prot_flags: u32,
) callconv(.c) i32 {
    const valid_mask = ZRT_PROT_READ | ZRT_PROT_WRITE | ZRT_PROT_EXEC;
    if ((prot_flags & ~valid_mask) != 0) return @backingInt(ZrtStatus.invalid_arg);
    if (len == 0) return @backingInt(ZrtStatus.ok);
    const p = ptr orelse return @backingInt(ZrtStatus.invalid_arg);

    const addr = @intFromPtr(p);
    const page_sz = @max(mem_mod.pageSize(), 4096);
    const offset = addr % page_sz;
    const aligned_addr = addr - offset;
    if (aligned_addr == 0 or aligned_addr % 4096 != 0) {
        return @backingInt(ZrtStatus.invalid_arg);
    }
    const aligned_len = std.math.add(usize, len, offset) catch return @backingInt(ZrtStatus.invalid_arg);

    const aligned_ptr: [*]align(4096) u8 = @ptrFromInt(aligned_addr);
    const prot: types.Protection = .{
        .read = (prot_flags & ZRT_PROT_READ) != 0,
        .write = (prot_flags & ZRT_PROT_WRITE) != 0,
        .exec = (prot_flags & ZRT_PROT_EXEC) != 0,
    };
    mem_mod.protect(aligned_ptr, aligned_len, prot) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

// ============================================================================
// Filesystem
// ============================================================================

pub export fn zrt_fs_open_read_nofollow(
    path_ptr: ?[*]const u8,
    path_len: usize,
    out_file: ?*?*ZrtFile,
) callconv(.c) i32 {
    const out = out_file orelse return @backingInt(ZrtStatus.invalid_arg);
    out.* = null;
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);

    var handle = fs_mod.openReadNoFollow(path) catch |err| return mapError(err);
    const box = c_alloc.create(FileBox) catch {
        fs_mod.close(&handle);
        return @backingInt(ZrtStatus.out_of_memory);
    };
    box.* = .{ .handle = handle };
    out.* = @ptrCast(box);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_open_write_create(
    path_ptr: ?[*]const u8,
    path_len: usize,
    mode: u32,
    out_file: ?*?*ZrtFile,
) callconv(.c) i32 {
    const out = out_file orelse return @backingInt(ZrtStatus.invalid_arg);
    out.* = null;
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);

    var handle = fs_mod.openWriteCreate(path, mode) catch |err| return mapError(err);
    const box = c_alloc.create(FileBox) catch {
        fs_mod.close(&handle);
        return @backingInt(ZrtStatus.out_of_memory);
    };
    box.* = .{ .handle = handle };
    out.* = @ptrCast(box);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_close(file: ?*ZrtFile) callconv(.c) void {
    const box = asFileBox(file) orelse return;
    fs_mod.close(&box.handle);
    c_alloc.destroy(box);
}

pub export fn zrt_fs_read(
    file: ?*ZrtFile,
    out_buf: ?[*]u8,
    buf_len: usize,
    out_read: ?*usize,
) callconv(.c) i32 {
    const read_ptr = out_read orelse return @backingInt(ZrtStatus.invalid_arg);
    read_ptr.* = 0;
    const box = asFileBox(file) orelse return @backingInt(ZrtStatus.bad_handle);
    if (buf_len == 0) return @backingInt(ZrtStatus.ok);
    const buf = out_buf orelse return @backingInt(ZrtStatus.invalid_arg);

    const n = fs_mod.read(box.handle, buf[0..buf_len]) catch |err| return mapError(err);
    read_ptr.* = n;
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_seek(
    file: ?*ZrtFile,
    offset: i64,
    out_pos: ?*u64,
) callconv(.c) i32 {
    if (out_pos) |pos_ptr| pos_ptr.* = 0;
    const box = asFileBox(file) orelse return @backingInt(ZrtStatus.bad_handle);
    if (offset < 0) return @backingInt(ZrtStatus.invalid_arg);

    const pos = fs_mod.seek(box.handle, offset) catch |err| return mapError(err);
    if (out_pos) |pos_ptr| pos_ptr.* = pos;
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_write_all(
    file: ?*ZrtFile,
    data_ptr: ?[*]const u8,
    data_len: usize,
) callconv(.c) i32 {
    const box = asFileBox(file) orelse return @backingInt(ZrtStatus.bad_handle);
    const bytes = optionalSlice(data_ptr, data_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    if (bytes.len == 0) return @backingInt(ZrtStatus.ok);

    fs_mod.writeAll(box.handle, bytes) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_stat_fd(
    file: ?*ZrtFile,
    out_stat: ?*ZrtFileStat,
) callconv(.c) i32 {
    const st_out = out_stat orelse return @backingInt(ZrtStatus.invalid_arg);
    const box = asFileBox(file) orelse return @backingInt(ZrtStatus.bad_handle);

    const st = fs_mod.statFd(box.handle) catch |err| return mapError(err);
    st_out.* = toZrtFileStat(st);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_stat_path(
    path_ptr: ?[*]const u8,
    path_len: usize,
    out_stat: ?*ZrtFileStat,
) callconv(.c) i32 {
    const st_out = out_stat orelse return @backingInt(ZrtStatus.invalid_arg);
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);

    const st = fs_mod.statPath(path) catch |err| return mapError(err);
    st_out.* = toZrtFileStat(st);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_create_dir_all(
    path_ptr: ?[*]const u8,
    path_len: usize,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.createDirAll(path) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_chmod_owner_only(
    path_ptr: ?[*]const u8,
    path_len: usize,
    is_dir: bool,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.chmodOwnerOnly(path, is_dir) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_atomic_copy_file(
    src_ptr: ?[*]const u8,
    src_len: usize,
    dst_ptr: ?[*]const u8,
    dst_len: usize,
) callconv(.c) i32 {
    const src = requiredSlice(src_ptr, src_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const dst = requiredSlice(dst_ptr, dst_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.atomicCopyFile(src, dst) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_append_file(
    path_ptr: ?[*]const u8,
    path_len: usize,
    data_ptr: ?[*]const u8,
    data_len: usize,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const bytes = optionalSlice(data_ptr, data_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.appendFile(path, bytes) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_unlink(
    path_ptr: ?[*]const u8,
    path_len: usize,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.unlink(path) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_fs_rename(
    old_ptr: ?[*]const u8,
    old_len: usize,
    new_ptr: ?[*]const u8,
    new_len: usize,
) callconv(.c) i32 {
    const old_path = requiredSlice(old_ptr, old_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const new_path = requiredSlice(new_ptr, new_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    fs_mod.rename(old_path, new_path) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub const ZrtFsDirEntryCallback = *const fn (
    ctx: ?*anyopaque,
    name_ptr: [*]const u8,
    name_len: usize,
    is_dir: u8,
    is_symlink: u8,
) callconv(.c) i32;

const ListDirAdapter = struct {
    cb: ZrtFsDirEntryCallback,
    ctx: ?*anyopaque,

    fn trampoline(raw_ctx: ?*anyopaque, name: []const u8, is_dir: bool, is_symlink: bool) bool {
        const self: *ListDirAdapter = @ptrCast(@alignCast(raw_ctx orelse return false));
        const rc = self.cb(
            self.ctx,
            name.ptr,
            name.len,
            if (is_dir) 1 else 0,
            if (is_symlink) 1 else 0,
        );
        return rc == 0;
    }
};

/// Lists non-dot entries in directory `path` without heap allocation.
/// Stops early and returns `ZRT_OK` when `cb` returns a non-zero value.
pub export fn zrt_fs_list_dir(
    path_ptr: ?[*]const u8,
    path_len: usize,
    cb: ?ZrtFsDirEntryCallback,
    ctx: ?*anyopaque,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const callback = cb orelse return @backingInt(ZrtStatus.invalid_arg);
    var adapter: ListDirAdapter = .{
        .cb = callback,
        .ctx = ctx,
    };
    fs_mod.listDir(path, ListDirAdapter.trampoline, @ptrCast(&adapter)) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

// ============================================================================
// Signal / Crash Handler
// ============================================================================

pub export fn zrt_signal_install_crash_handler(
    path_ptr: ?[*]const u8,
    path_len: usize,
) callconv(.c) i32 {
    const path = requiredSlice(path_ptr, path_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    signal_mod.installCrashHandler(path) catch |err| return mapError(err);
    return @backingInt(ZrtStatus.ok);
}

pub export fn zrt_signal_is_crash_handler_installed() callconv(.c) bool {
    return signal_mod.isCrashHandlerInstalled();
}

// ============================================================================
// Input
// ============================================================================

pub export fn zrt_input_from_native_scancode(code: u32) callconv(.c) u16 {
    return @backingInt(input_mod.fromNativeScancode(code));
}

// ============================================================================
// Font Cache
// ============================================================================

pub export fn zrt_font_cache_prewarm() callconv(.c) void {
    font_cache_mod.prewarm();
}

// ============================================================================
// Logging
// ============================================================================

pub export fn zrt_log_write(
    level: u32,
    tag_ptr: ?[*]const u8,
    tag_len: usize,
    msg_ptr: ?[*]const u8,
    msg_len: usize,
) callconv(.c) void {
    const lvl: log_mod.Level = switch (level) {
        0 => .debug,
        1 => .info,
        2 => .warn,
        3 => .err,
        else => return,
    };
    const tag = optionalSlice(tag_ptr, tag_len) orelse "";
    const msg = optionalSlice(msg_ptr, msg_len) orelse "";
    log_mod.write(lvl, tag, "{s}", .{msg});
}

// ============================================================================
// Native File Picker Dialog & File URI Decoding
// ============================================================================

pub export fn zrt_dialog_decode_file_uri(
    uri_ptr: ?[*]const u8,
    uri_len: usize,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const uri = requiredSlice(uri_ptr, uri_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const decoded = dialog_mod.percentDecodeFileUri(c_alloc, uri) catch |err| return mapError(err);
    defer c_alloc.free(decoded);
    return writeOutString(decoded, out_buf, out_cap, out_len);
}

pub export fn zrt_dialog_open_file(
    title_ptr: ?[*]const u8,
    title_len: usize,
    multiple: bool,
    directory: bool,
    out_buf: ?[*]u8,
    out_cap: usize,
    out_len: ?*usize,
    out_cancelled: ?*bool,
) callconv(.c) i32 {
    if (out_cancelled) |c| c.* = false;
    if (out_len) |l| l.* = 0;
    if (out_buf == null or out_cap == 0) return @backingInt(ZrtStatus.invalid_arg);
    const title_raw = optionalSlice(title_ptr, title_len) orelse return @backingInt(ZrtStatus.invalid_arg);
    const title = if (title_raw.len > 0) title_raw else "Open File";

    var res = dialog_mod.openFile(c_alloc, .{
        .title = title,
        .multiple = multiple,
        .directory = directory,
    }) catch |err| return mapError(err);
    defer res.deinit(c_alloc);

    if (res.cancelled) {
        if (out_cancelled) |c| c.* = true;
        if (out_buf) |b| {
            if (out_cap > 0) b[0] = 0;
        }
        return @backingInt(ZrtStatus.ok);
    }

    if (res.paths.len == 0) {
        return writeOutString("", out_buf, out_cap, out_len);
    }

    var total_len: usize = 0;
    for (res.paths, 0..) |p, idx| {
        if (idx > 0) {
            total_len = std.math.add(usize, total_len, 1) catch return @backingInt(ZrtStatus.out_of_memory);
        }
        total_len = std.math.add(usize, total_len, p.len) catch return @backingInt(ZrtStatus.out_of_memory);
    }

    const joined = c_alloc.alloc(u8, total_len) catch return @backingInt(ZrtStatus.out_of_memory);
    defer c_alloc.free(joined);

    var pos: usize = 0;
    for (res.paths, 0..) |p, idx| {
        if (idx > 0) {
            joined[pos] = 0;
            pos += 1;
        }
        if (p.len > 0) {
            @memcpy(joined[pos .. pos + p.len], p);
            pos += p.len;
        }
    }

    return writeOutString(joined, out_buf, out_cap, out_len);
}

// ============================================================================
// Legacy Event Loop & Clock Exports (`zr_*`, preserved for backwards compat)
// ============================================================================

pub export fn zr_clock_now_ns() callconv(.c) u64 {
    return clock.nowNs();
}

pub export fn zr_loop_create() callconv(.c) ?*ZrLoop {
    const obj = c_alloc.create(loop_mod.Loop) catch return null;
    obj.* = loop_mod.Loop.init(c_alloc) catch {
        c_alloc.destroy(obj);
        return null;
    };
    return @ptrCast(obj);
}

pub export fn zr_loop_destroy(loop: ?*ZrLoop) callconv(.c) void {
    const l = asLoop(loop) orelse return;
    const allocator = l.allocator;
    l.deinit();
    allocator.destroy(l);
}

pub export fn zr_loop_wake(loop: ?*ZrLoop) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    return l.wake();
}

pub export fn zr_loop_add_fd(loop: ?*ZrLoop, fd: i32, token: u64, interest_mask: u32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    if (fd < 0) return false;
    l.addFd(fd, token, loop_mod.EventMask.fromU32(interest_mask)) catch return false;
    return true;
}

pub export fn zr_loop_mod_fd(loop: ?*ZrLoop, fd: i32, token: u64, interest_mask: u32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    if (fd < 0) return false;
    l.modFd(fd, token, loop_mod.EventMask.fromU32(interest_mask)) catch return false;
    return true;
}

pub export fn zr_loop_remove_fd(loop: ?*ZrLoop, fd: i32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    if (fd < 0) return false;
    l.removeFd(fd) catch return false;
    return true;
}

pub export fn zr_loop_add_timer(
    loop: ?*ZrLoop,
    delay_ns: u64,
    interval_ns: u64,
    cb: ?ZrTimerCallback,
    userdata: ?*anyopaque,
) callconv(.c) u64 {
    const l = asLoop(loop) orelse return 0;
    const callback = cb orelse return 0;
    return l.addTimer(delay_ns, interval_ns, callback, userdata) catch 0;
}

pub export fn zr_loop_cancel_timer(loop: ?*ZrLoop, timer_id: u64) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    return l.cancelTimer(timer_id);
}

pub export fn zr_loop_poll(
    loop: ?*ZrLoop,
    out_events: ?[*]ZrReadyEvent,
    max_events: usize,
    max_timeout_ms: i32,
) callconv(.c) i32 {
    const l = asLoop(loop) orelse return -1;
    if (out_events == null and max_events > 0) return -1;
    const slice: []ZrReadyEvent = if (out_events) |ptr| ptr[0..max_events] else &.{};
    const n = l.poll(slice, max_timeout_ms) catch return -1;
    return @intCast(n);
}

// ============================================================================
// Unit & Integration Tests
// ============================================================================

test "C ABI lifecycle and timer (legacy zr_*)" {
    const l = zr_loop_create() orelse return error.CreateFailed;
    defer zr_loop_destroy(l);

    try std.testing.expect(zr_clock_now_ns() > 0);
    try std.testing.expect(zr_loop_wake(l));

    var ev: [4]ZrReadyEvent = undefined;
    const n = zr_loop_poll(l, &ev, ev.len, 10);
    try std.testing.expectEqual(@as(i32, 0), n);
}

test "C ABI: version, null-pointer safety, and invalid args" {
    try std.testing.expectEqual(@as(u32, 1), zrt_abi_version());

    // Env invalid args
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_env_get(null, 0, null, 0, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_env_get_non_empty(null, 4, null, 0, null));
    try std.testing.expect(!zrt_env_is_truthy(null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_env_set(null, 0, null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_env_unset(null, 0));

    // Dirs invalid args
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dirs_profile(null, 0, null, 0, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dirs_cache(null, 0, null, 0, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dirs_data(null, 0, null, 0, null));

    // DynLib invalid args
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dynlib_open(null, 0, null));
    var lib: ?*ZrtDynLib = null;
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dynlib_open(null, 0, &lib));
    zrt_dynlib_close(null);
    try std.testing.expectEqual(@as(?*anyopaque, null), zrt_dynlib_lookup(null, null, 0));
    try std.testing.expectEqual(@as(?*anyopaque, null), zrt_dynlib_lookup_global(null, 0));

    // Mem invalid args & zero-length no-op
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_mem_protect(null, 4096, ZRT_PROT_READ));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(null, 0, ZRT_PROT_READ));
    var unaligned_byte: u8 = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(@ptrCast(&unaligned_byte), 0, ZRT_PROT_READ));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_mem_protect(@ptrCast(&unaligned_byte), 4096, 0xFF));

    // Fs invalid args & bad handles
    var f: ?*ZrtFile = null;
    var st: ZrtFileStat = .{};
    var nread: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_open_read_nofollow(null, 0, &f));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_open_write_create(null, 0, 0o600, &f));
    zrt_fs_close(null);
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_read(null, null, 0, &nread));
    var seek_pos: u64 = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_seek(null, 0, &seek_pos));
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_write_all(null, null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_stat_fd(null, &st));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_stat_path(null, 0, &st));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_create_dir_all(null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_chmod_owner_only(null, 0, false));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_atomic_copy_file(null, 0, null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_append_file(null, 0, null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_unlink(null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_rename(null, 0, null, 0));

    // Signal invalid args
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_signal_install_crash_handler(null, 0));

    // Process invalid write
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_write_stdout(null, 4));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_write_stderr(null, 4));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_process_write_stdout(null, 0));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_process_write_stderr(null, 0));
}

test "C ABI: buffer-too-small size query and retry (env, dirs, process, dynlib)" {
    // Process uid/user tag query + retry
    var req_len: usize = 0;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.buffer_too_small),
        zrt_process_uid_or_user_tag(null, 0, &req_len),
    );
    try std.testing.expect(req_len > 0);
    var tag_buf: [256]u8 = undefined;
    var actual_len: usize = 0;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.ok),
        zrt_process_uid_or_user_tag(&tag_buf, req_len + 1, &actual_len),
    );
    try std.testing.expectEqual(req_len, actual_len);
    try std.testing.expectEqual(@as(u8, 0), tag_buf[actual_len]);

    // Dynlib shared ext query + retry
    var ext_len: usize = 0;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.buffer_too_small),
        zrt_dynlib_shared_ext(null, 0, &ext_len),
    );
    try std.testing.expect(ext_len >= 3);
    var ext_buf: [16]u8 = undefined;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.buffer_too_small),
        zrt_dynlib_shared_ext(&ext_buf, ext_len, &ext_len),
    );
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.ok),
        zrt_dynlib_shared_ext(&ext_buf, ext_len + 1, &ext_len),
    );
    try std.testing.expectEqual(@as(u8, '.'), ext_buf[0]);
    try std.testing.expectEqual(@as(u8, 0), ext_buf[ext_len]);

    // Env set / get / get_non_empty / is_truthy / unset
    const key = "ZRT_C_ABI_UNIT_TEST_KEY";
    const val = "true";
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_env_set(key.ptr, key.len, val.ptr, val.len));
    defer _ = zrt_env_unset(key.ptr, key.len);

    try std.testing.expect(zrt_env_is_truthy(key.ptr, key.len));

    var env_len: usize = 0;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.buffer_too_small),
        zrt_env_get(key.ptr, key.len, null, 0, &env_len),
    );
    try std.testing.expectEqual(@as(usize, 4), env_len);

    var env_buf: [16]u8 = undefined;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.ok),
        zrt_env_get_non_empty(key.ptr, key.len, &env_buf, env_buf.len, &env_len),
    );
    try std.testing.expectEqualStrings("true", env_buf[0..env_len]);
    try std.testing.expectEqual(@as(u8, 0), env_buf[env_len]);

    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_env_unset(key.ptr, key.len));
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.not_found),
        zrt_env_get(key.ptr, key.len, &env_buf, env_buf.len, &env_len),
    );
    try std.testing.expect(!zrt_env_is_truthy(key.ptr, key.len));

    // Dirs
    const app = "zrt-cabi-test";
    var dir_buf: [512]u8 = undefined;
    var dir_len: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_temp(&dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_current(&dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_profile(app.ptr, app.len, &dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_cache(app.ptr, app.len, &dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_data(app.ptr, app.len, &dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_downloads(&dir_buf, dir_buf.len, &dir_len));
    try std.testing.expect(dir_len > 0);
}

test "C ABI: fs open, write, append, read, stat, atomic_copy, rename, unlink" {
    var tmp_buf: [512]u8 = undefined;
    var tmp_len: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_temp(&tmp_buf, tmp_buf.len, &tmp_len));
    const tmp = tmp_buf[0..tmp_len];

    var path_a_buf: [600]u8 = undefined;
    const path_a = try std.fmt.bufPrint(&path_a_buf, "{s}/zrt_cabi_a_{d}.txt", .{ tmp, zrt_process_pid() });
    var path_b_buf: [600]u8 = undefined;
    const path_b = try std.fmt.bufPrint(&path_b_buf, "{s}/zrt_cabi_b_{d}.txt", .{ tmp, zrt_process_pid() });
    var path_c_buf: [600]u8 = undefined;
    const path_c = try std.fmt.bufPrint(&path_c_buf, "{s}/zrt_cabi_c_{d}.txt", .{ tmp, zrt_process_pid() });

    defer _ = zrt_fs_unlink(path_a.ptr, path_a.len);
    defer _ = zrt_fs_unlink(path_b.ptr, path_b.len);
    defer _ = zrt_fs_unlink(path_c.ptr, path_c.len);

    // Create & write
    var wf: ?*ZrtFile = null;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_open_write_create(path_a.ptr, path_a.len, 0o600, &wf));
    try std.testing.expect(wf != null);
    const payload = "zrt-c-abi";
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_write_all(wf, payload.ptr, payload.len));
    zrt_fs_close(wf);

    // Append
    const suffix = "-ok";
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_append_file(path_a.ptr, path_a.len, suffix.ptr, suffix.len));

    // Open read, stat_fd, read
    var rf: ?*ZrtFile = null;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_open_read_nofollow(path_a.ptr, path_a.len, &rf));
    defer zrt_fs_close(rf);

    var st_fd: ZrtFileStat = .{};
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_stat_fd(rf, &st_fd));
    try std.testing.expectEqual(@as(u64, 12), st_fd.size);
    try std.testing.expectEqual(@as(u8, 1), st_fd.is_regular);

    var rbuf: [32]u8 = undefined;
    var nread: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_read(rf, &rbuf, rbuf.len, &nread));
    try std.testing.expectEqualStrings("zrt-c-abi-ok", rbuf[0..nread]);

    // Atomic copy + stat_path + rename + unlink
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_atomic_copy_file(path_a.ptr, path_a.len, path_b.ptr, path_b.len));
    var st_path: ZrtFileStat = .{};
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_stat_path(path_b.ptr, path_b.len, &st_path));
    try std.testing.expectEqual(@as(u64, 12), st_path.size);

    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_rename(path_b.ptr, path_b.len, path_c.ptr, path_c.len));
    try std.testing.expectEqual(@backingInt(ZrtStatus.not_found), zrt_fs_stat_path(path_b.ptr, path_b.len, &st_path));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_stat_path(path_c.ptr, path_c.len, &st_path));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_unlink(path_c.ptr, path_c.len));
}

test "C ABI: time, mem, dynlib global lookup, input, font_cache, log" {
    const t0 = zrt_time_monotonic_ns();
    zrt_time_sleep_ns(1 * std.time.ns_per_ms);
    const t1 = zrt_time_monotonic_ns();
    try std.testing.expect(t1 >= t0);
    try std.testing.expect(zrt_time_realtime_secs() > 1_577_836_800);

    try std.testing.expect(zrt_process_pid() > 0);
    try std.testing.expect(zrt_process_tid() > 0);
    try std.testing.expect(zrt_mem_page_size() >= 4096);

    const page_sz = zrt_mem_page_size();
    const pages = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(4096), page_sz * 2);
    defer std.heap.page_allocator.free(pages);
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(@ptrCast(pages.ptr), page_sz, ZRT_PROT_READ));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(@ptrCast(pages.ptr), page_sz, ZRT_PROT_READ | ZRT_PROT_WRITE));
    // Unaligned pointer crossing into second page rounds down to page boundary and covers [aligned_start, ptr + len)
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(@ptrCast(pages.ptr + 137), page_sz, ZRT_PROT_READ));
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_mem_protect(@ptrCast(pages.ptr + 137), page_sz, ZRT_PROT_READ | ZRT_PROT_WRITE));

    if (builtin.os.tag == .linux) {
        const sym = "malloc";
        try std.testing.expect(zrt_dynlib_lookup_global(sym.ptr, sym.len) != null);
        try std.testing.expectEqual(@backingInt(types.KeyCode.escape), zrt_input_from_native_scancode(1));
    }

    zrt_font_cache_prewarm();
    // Filtered debug log and invalid level should be safe no-ops
    const tag = "cabi";
    const msg = "smoke";
    zrt_log_write(0, tag.ptr, tag.len, msg.ptr, msg.len);
    zrt_log_write(99, null, 0, null, 0);
}

test "C ABI: process decode_wait_status, poll_read_pipe/poll_exit_pipe invalid args, dialog decode_file_uri" {
    // decode_wait_status
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_decode_wait_status(0, null));
    var st: ZrtExitStatus = .{};
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_process_decode_wait_status(42 << 8, &st));
    try std.testing.expectEqual(ZRT_EXIT_EXITED, st.kind);
    try std.testing.expectEqual(@as(i32, 42), st.code);

    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_process_decode_wait_status(11, &st));
    try std.testing.expectEqual(ZRT_EXIT_SIGNALED, st.kind);
    try std.testing.expectEqual(@as(i32, 11), st.code);

    // poll_read_pipe & poll_exit_pipe invalid arg / bad handle safety
    var pstate: u8 = 0;
    var pread: usize = 0;
    var pbuf: [8]u8 = undefined;
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_read_pipe(0, &pbuf, pbuf.len, 0, null, &pread));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_read_pipe(0, null, 8, 0, &pstate, &pread));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_read_pipe(0, &pbuf, 0, 0, &pstate, &pread));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_read_pipe(0, &pbuf, pbuf.len, -1, &pstate, &pread));
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_process_poll_read_pipe(-1, &pbuf, pbuf.len, 0, &pstate, &pread));

    var ready: bool = false;
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_exit_pipe(0, 0, null, &st));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_exit_pipe(0, 0, &ready, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_process_poll_exit_pipe(0, -1, &ready, &st));
    try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_process_poll_exit_pipe(-1, 0, &ready, &st));

    // dialog decode_file_uri
    const uri = "file:///tmp/my%20file.txt";
    var ulen: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dialog_decode_file_uri(null, 0, null, 0, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.buffer_too_small), zrt_dialog_decode_file_uri(uri.ptr, uri.len, null, 0, &ulen));
    try std.testing.expectEqual(@as(usize, 16), ulen);

    var ubuf: [32]u8 = undefined;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dialog_decode_file_uri(uri.ptr, uri.len, &ubuf, ubuf.len, &ulen));
    try std.testing.expectEqualStrings("/tmp/my file.txt", ubuf[0..ulen]);
    try std.testing.expectEqual(@as(u8, 0), ubuf[ulen]);

    const bad_uri = "file:///tmp/bad%00.txt";
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_dialog_decode_file_uri(bad_uri.ptr, bad_uri.len, &ubuf, ubuf.len, &ulen));
}

test "C ABI: audit regressions (dialog null/zero cap, loop null events & negative fd, unaligned handles)" {
    // Finding #4: zrt_dialog_open_file rejects NULL out_buf or zero out_cap without opening modal UI
    var dlen: usize = 99;
    var cancelled: bool = true;
    var dbuf: [16]u8 = undefined;
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.invalid_arg),
        zrt_dialog_open_file(null, 0, false, false, null, 0, &dlen, &cancelled),
    );
    try std.testing.expectEqual(@as(usize, 0), dlen);
    try std.testing.expect(!cancelled);

    try std.testing.expectEqual(
        @backingInt(ZrtStatus.invalid_arg),
        zrt_dialog_open_file(null, 0, false, false, null, 64, &dlen, &cancelled),
    );
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.invalid_arg),
        zrt_dialog_open_file(null, 0, false, false, &dbuf, 0, &dlen, &cancelled),
    );

    // Findings #3 & #11: zr_loop negative fd rejection & NULL out_events with max_events > 0
    const l = zr_loop_create() orelse return error.CreateFailed;
    defer zr_loop_destroy(l);

    try std.testing.expect(!zr_loop_add_fd(l, -1, 1, 1));
    try std.testing.expect(!zr_loop_mod_fd(l, -1, 1, 1));
    try std.testing.expect(!zr_loop_remove_fd(l, -1));
    try std.testing.expectEqual(@as(i32, -1), zr_loop_poll(l, null, 16, 0));
    try std.testing.expectEqual(@as(i32, 0), zr_loop_poll(l, null, 0, 0));

    // Finding #15: unaligned opaque handle pointers rejected without UB/panic
    var raw_storage: [16]u8 align(16) = @splat(0);
    const unaligned_addr: usize = @intFromPtr(&raw_storage[1]);
    const bad_file: *ZrtFile = @ptrFromInt(unaligned_addr);
    const bad_lib: *ZrtDynLib = @ptrFromInt(unaligned_addr);
    const bad_loop: *ZrLoop = @ptrFromInt(unaligned_addr);

    if (@alignOf(FileBox) > 1) {
        var nread: usize = 0;
        try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_read(bad_file, &dbuf, dbuf.len, &nread));
        try std.testing.expectEqual(@backingInt(ZrtStatus.bad_handle), zrt_fs_write_all(bad_file, &dbuf, 1));
        zrt_fs_close(bad_file);
    }
    if (@alignOf(DynLibBox) > 1) {
        const sym = "malloc";
        try std.testing.expectEqual(@as(?*anyopaque, null), zrt_dynlib_lookup(bad_lib, sym.ptr, sym.len));
        zrt_dynlib_close(bad_lib);
    }
    if (@alignOf(loop_mod.Loop) > 1) {
        try std.testing.expect(!zr_loop_wake(bad_loop));
        try std.testing.expectEqual(@as(i32, -1), zr_loop_poll(bad_loop, null, 0, 0));
        zr_loop_destroy(bad_loop);
    }
}

test "C ABI: zrt_fs_list_dir (entries, is_dir, dot skip, early stop, errors, null checks)" {
    const State = struct {
        seen_file_a: bool = false,
        seen_file_b: bool = false,
        seen_subdir: bool = false,
        seen_dot: bool = false,
        count: usize = 0,
        stop_after: usize = 0,

        fn onEntry(
            raw_ctx: ?*anyopaque,
            name_ptr: [*]const u8,
            name_len: usize,
            is_dir: u8,
            is_symlink: u8,
        ) callconv(.c) i32 {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx orelse return 1));
            const name = name_ptr[0..name_len];
            self.count += 1;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) {
                self.seen_dot = true;
            } else if (std.mem.eql(u8, name, "alpha.txt") and is_dir == 0 and is_symlink == 0) {
                self.seen_file_a = true;
            } else if (std.mem.eql(u8, name, "beta.txt") and is_dir == 0 and is_symlink == 0) {
                self.seen_file_b = true;
            } else if (std.mem.eql(u8, name, "subdir") and is_dir == 1 and is_symlink == 0) {
                self.seen_subdir = true;
            }
            if (self.stop_after > 0 and self.count >= self.stop_after) {
                return 1;
            }
            return 0;
        }
    };

    // Null-pointer and empty-path checks
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_list_dir(null, 0, State.onEntry, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_list_dir(null, 4, State.onEntry, null));
    const missing = "/tmp/zrt_cabi_definitely_missing_dir_123456";
    try std.testing.expectEqual(@backingInt(ZrtStatus.invalid_arg), zrt_fs_list_dir(missing.ptr, missing.len, null, null));
    try std.testing.expectEqual(@backingInt(ZrtStatus.not_found), zrt_fs_list_dir(missing.ptr, missing.len, State.onEntry, null));

    // Create temp directory structure with two files and one subdirectory
    var tmp_buf: [512]u8 = undefined;
    var tmp_len: usize = 0;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_dirs_temp(&tmp_buf, tmp_buf.len, &tmp_len));
    const tmp = tmp_buf[0..tmp_len];

    var root_buf: [600]u8 = undefined;
    const root_dir = try std.fmt.bufPrint(&root_buf, "{s}/zrt_cabi_listdir_{d}", .{ tmp, zrt_process_pid() });
    var sub_buf: [640]u8 = undefined;
    const sub_dir = try std.fmt.bufPrint(&sub_buf, "{s}/subdir", .{root_dir});
    var file_a_buf: [640]u8 = undefined;
    const file_a = try std.fmt.bufPrint(&file_a_buf, "{s}/alpha.txt", .{root_dir});
    var file_b_buf: [640]u8 = undefined;
    const file_b = try std.fmt.bufPrint(&file_b_buf, "{s}/beta.txt", .{root_dir});

    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_create_dir_all(sub_dir.ptr, sub_dir.len));
    defer {
        _ = zrt_fs_unlink(file_a.ptr, file_a.len);
        _ = zrt_fs_unlink(file_b.ptr, file_b.len);
        if (builtin.os.tag == .linux) {
            var zsub: [641]u8 = undefined;
            @memcpy(zsub[0..sub_dir.len], sub_dir);
            zsub[sub_dir.len] = 0;
            _ = std.os.linux.unlinkat(std.os.linux.AT.FDCWD, zsub[0..sub_dir.len :0].ptr, std.os.linux.AT.REMOVEDIR);
            var zroot: [601]u8 = undefined;
            @memcpy(zroot[0..root_dir.len], root_dir);
            zroot[root_dir.len] = 0;
            _ = std.os.linux.unlinkat(std.os.linux.AT.FDCWD, zroot[0..root_dir.len :0].ptr, std.os.linux.AT.REMOVEDIR);
        }
    }

    var wf: ?*ZrtFile = null;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_open_write_create(file_a.ptr, file_a.len, 0o600, &wf));
    zrt_fs_close(wf);
    wf = null;
    try std.testing.expectEqual(@backingInt(ZrtStatus.ok), zrt_fs_open_write_create(file_b.ptr, file_b.len, 0o600, &wf));
    zrt_fs_close(wf);

    // Non-directory path returns invalid_arg (NotDir)
    var st_nd: State = .{};
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.invalid_arg),
        zrt_fs_list_dir(file_a.ptr, file_a.len, State.onEntry, @ptrCast(&st_nd)),
    );

    // Full listing
    var st_full: State = .{};
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.ok),
        zrt_fs_list_dir(root_dir.ptr, root_dir.len, State.onEntry, @ptrCast(&st_full)),
    );
    try std.testing.expect(!st_full.seen_dot);
    try std.testing.expect(st_full.seen_file_a);
    try std.testing.expect(st_full.seen_file_b);
    try std.testing.expect(st_full.seen_subdir);
    try std.testing.expectEqual(@as(usize, 3), st_full.count);

    // Early stop after 1 entry
    var st_early: State = .{ .stop_after = 1 };
    try std.testing.expectEqual(
        @backingInt(ZrtStatus.ok),
        zrt_fs_list_dir(root_dir.ptr, root_dir.len, State.onEntry, @ptrCast(&st_early)),
    );
    try std.testing.expectEqual(@as(usize, 1), st_early.count);
}
