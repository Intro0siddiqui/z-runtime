//! Windows process identity & raw stdio backend.

const std = @import("std");
const windows = std.os.windows;

const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));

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
extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) callconv(.winapi) u32;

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

fn writeHandle(std_handle_id: u32, bytes: []const u8) !void {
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
pub fn writeStdout(bytes: []const u8) !void {
    return writeHandle(STD_OUTPUT_HANDLE, bytes);
}

/// Writes all bytes directly to standard error.
pub fn writeStderr(bytes: []const u8) !void {
    return writeHandle(STD_ERROR_HANDLE, bytes);
}
