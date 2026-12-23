//! Windows process identity, raw stdio, and exit-pipe polling backend.

const std = @import("std");
const windows = std.os.windows;
const types = @import("../../types.zig");
const time = @import("../../time.zig");

const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));

const ERROR_INVALID_HANDLE: u32 = 6;
const ERROR_BROKEN_PIPE: u32 = 109;
const ERROR_PIPE_NOT_CONNECTED: u32 = 233;

extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn WriteFile(
    hFile: windows.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) c_int;
extern "kernel32" fn ReadFile(
    hFile: windows.HANDLE,
    lpBuffer: [*]u8,
    nNumberOfBytesToRead: u32,
    lpNumberOfBytesRead: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) c_int;
extern "kernel32" fn PeekNamedPipe(
    hNamedPipe: windows.HANDLE,
    lpBuffer: ?[*]u8,
    nBufferSize: u32,
    lpBytesRead: ?*u32,
    lpTotalBytesAvail: ?*u32,
    lpBytesLeftThisMessage: ?*u32,
) callconv(.winapi) c_int;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn Sleep(dwMilliseconds: u32) callconv(.winapi) void;
extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) callconv(.winapi) u32;

const SW_SHOWNORMAL: c_int = 1;

extern "shell32" fn ShellExecuteA(
    hwnd: ?windows.HANDLE,
    lpOperation: ?[*:0]const u8,
    lpFile: [*:0]const u8,
    lpParameters: ?[*:0]const u8,
    lpDirectory: ?[*:0]const u8,
    nShowCmd: c_int,
) callconv(.winapi) ?*anyopaque;

pub const Error = error{
    InvalidArgument,
    InvalidUri,
    UriTooLong,
    InvalidStdHandle,
    BadFileDescriptor,
    WriteFailed,
    WriteZero,
    InputOutput,
    EndOfStream,
    TimedOut,
    OpenFailed,
    Unsupported,
};

fn decodeWindowsHandle(raw_handle: i64) Error!windows.HANDLE {
    if (raw_handle == 0 or raw_handle == -1) return error.BadFileDescriptor;
    const raw_u64: u64 = @bitCast(raw_handle);
    if (raw_u64 > std.math.maxInt(usize)) return error.BadFileDescriptor;
    const handle_int: usize = @intCast(raw_u64);
    if (handle_int == 0) return error.BadFileDescriptor;
    const handle: windows.HANDLE = @ptrFromInt(handle_int);
    if (handle == windows.INVALID_HANDLE_VALUE) return error.BadFileDescriptor;
    return handle;
}

/// Returns the current Windows process ID.
pub fn pid() u32 {
    return GetCurrentProcessId();
}

/// Returns the current Windows thread ID.
pub fn tid() u64 {
    return @as(u64, GetCurrentThreadId());
}

/// Reads `USERNAME` via `GetEnvironmentVariableW` into `buf`, falling back to `"user"`.
pub fn uidOrUserTag(buf: []u8) []const u8 {
    const fallback = "user";
    if (buf.len == 0) return buf[0..0];

    const key_w = [_:0]u16{ 'U', 'S', 'E', 'R', 'N', 'A', 'M', 'E' };
    var val_w: [256]u16 = undefined;
    const len = GetEnvironmentVariableW(&key_w, &val_w, @intCast(val_w.len));
    if (len > 0 and len < val_w.len) {
        if (std.unicode.utf16LeToUtf8(buf, val_w[0..len])) |utf8_len| {
            if (utf8_len > 0) return buf[0..utf8_len];
        } else |_| {}
    }

    const copy_len = @min(buf.len, fallback.len);
    @memcpy(buf[0..copy_len], fallback[0..copy_len]);
    return buf[0..copy_len];
}

fn writeHandle(std_handle_id: u32, bytes: []const u8) Error!void {
    if (bytes.len == 0) return;
    const raw = GetStdHandle(std_handle_id) orelse return error.InvalidStdHandle;
    if (raw == windows.INVALID_HANDLE_VALUE) return error.InvalidStdHandle;

    var offset: usize = 0;
    while (offset < bytes.len) {
        const remaining = bytes[offset..];
        const to_write: u32 = @intCast(@min(remaining.len, std.math.maxInt(u32)));
        var written: u32 = 0;
        if (WriteFile(raw, remaining.ptr, to_write, &written, null) == 0) {
            return error.WriteFailed;
        }
        if (written == 0) return error.WriteZero;
        offset += @as(usize, written);
    }
}

/// Writes all bytes directly to standard output.
pub fn writeStdout(bytes: []const u8) Error!void {
    return writeHandle(STD_OUTPUT_HANDLE, bytes);
}

/// Writes all bytes directly to standard error.
pub fn writeStderr(bytes: []const u8) Error!void {
    return writeHandle(STD_ERROR_HANDLE, bytes);
}

/// Polls a Windows pipe `HANDLE` using `PeekNamedPipe` + `ReadFile`, sleeping in
/// bounded slices up to a monotonic deadline when `timeout_ms > 0`.
pub fn pollReadPipe(raw_handle: i64, buf: []u8, timeout_ms: i32) Error!types.PipePollResult {
    const handle = try decodeWindowsHandle(raw_handle);
    if (timeout_ms < 0) return error.InvalidArgument;
    if (buf.len == 0) return error.InvalidArgument;

    const start_ns = if (timeout_ms > 0) time.monotonicNs() else 0;
    const deadline_ns = if (timeout_ms > 0)
        start_ns +| (@as(u64, @intCast(timeout_ms)) * std.time.ns_per_ms)
    else
        0;

    while (true) {
        var avail: u32 = 0;
        if (PeekNamedPipe(handle, null, 0, null, &avail, null) == 0) {
            const err_code = GetLastError();
            if (err_code == ERROR_BROKEN_PIPE or err_code == ERROR_PIPE_NOT_CONNECTED) {
                return .{ .state = .eof, .bytes_read = 0 };
            }
            if (err_code == ERROR_INVALID_HANDLE) return error.BadFileDescriptor;
            return error.InputOutput;
        }

        if (avail > 0) {
            const to_read: u32 = @intCast(@min(@min(buf.len, @as(usize, avail)), std.math.maxInt(u32)));
            var bytes_read: u32 = 0;
            if (ReadFile(handle, buf.ptr, to_read, &bytes_read, null) == 0) {
                const err_code = GetLastError();
                if (err_code == ERROR_BROKEN_PIPE or err_code == ERROR_PIPE_NOT_CONNECTED) {
                    return .{ .state = .eof, .bytes_read = 0 };
                }
                if (err_code == ERROR_INVALID_HANDLE) return error.BadFileDescriptor;
                return error.InputOutput;
            }
            if (bytes_read == 0) return .{ .state = .eof, .bytes_read = 0 };
            return .{ .state = .ready, .bytes_read = @as(usize, bytes_read) };
        }

        if (timeout_ms == 0) {
            return .{ .state = .pending, .bytes_read = 0 };
        }
        const now = time.monotonicNs();
        if (now >= deadline_ns) {
            return .{ .state = .pending, .bytes_read = 0 };
        }
        const rem_ns = deadline_ns - now;
        const rem_ms = (rem_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
        const slice_ms: u32 = @intCast(@min(@as(u64, 5), rem_ms));
        Sleep(slice_ms);
    }
}

/// Polls a supervisor exit-status pipe for a 4-byte Windows exit code (`u32`).
/// Returns `null` when pending, `error.EndOfStream` on EOF, `error.TimedOut` on partial
/// read timeout, or the decoded `ExitStatus`.
pub fn pollChildExitPipe(raw_handle: i64, timeout_ms: i32) Error!?types.ExitStatus {
    _ = try decodeWindowsHandle(raw_handle);
    if (timeout_ms < 0) return error.InvalidArgument;

    const start_ns = time.monotonicNs();
    const deadline_ns = start_ns +| (@as(u64, @intCast(timeout_ms)) * std.time.ns_per_ms);

    var raw_bytes: [4]u8 = undefined;
    var got: usize = 0;

    while (got < raw_bytes.len) {
        const remaining_ms: i32 = if (timeout_ms == 0) 0 else blk: {
            const now = time.monotonicNs();
            if (now >= deadline_ns) break :blk 0;
            const rem_ns = deadline_ns - now;
            const rem_ms = (rem_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
            break :blk @intCast(@min(rem_ms, @as(u64, std.math.maxInt(i32))));
        };

        const res = try pollReadPipe(raw_handle, raw_bytes[got..], remaining_ms);
        switch (res.state) {
            .ready => got += res.bytes_read,
            .eof => return error.EndOfStream,
            .pending => {
                if (got == 0) return null;
                return error.TimedOut;
            },
        }
    }

    const exit_code: u32 = @bitCast(raw_bytes);
    return types.ExitStatus.decodeWindowsExitCode(exit_code);
}

const max_uri_len: usize = 4096;

/// Detached arbitrary-argv spawning is not yet implemented on Windows.
pub fn spawnDetached(argv: []const [:0]const u8) Error!void {
    if (argv.len == 0 or argv[0].len == 0) return error.InvalidArgument;
    return error.Unsupported;
}

/// Opens `uri` with the Windows shell via `ShellExecuteA`.
pub fn openUri(uri: []const u8) Error!void {
    if (uri.len == 0) return error.InvalidUri;
    for (uri) |b| {
        if (b < 0x20 or b == 0x7f) return error.InvalidUri;
    }
    if (uri.len > max_uri_len) return error.UriTooLong;

    var uri_buf: [max_uri_len + 1]u8 = undefined;
    @memcpy(uri_buf[0..uri.len], uri);
    uri_buf[uri.len] = 0;
    const uri_z: [:0]const u8 = uri_buf[0..uri.len :0];

    const res = ShellExecuteA(null, "open", uri_z.ptr, null, null, SW_SHOWNORMAL);
    const code: usize = if (res) |p| @intFromPtr(p) else 0;
    if (code <= 32) return error.OpenFailed;
}
