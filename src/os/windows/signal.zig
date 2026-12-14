//! Windows crash exception handler backend using SetUnhandledExceptionFilter.

const std = @import("std");
const windows = std.os.windows;
const safety = @import("../../safety.zig");

const EXCEPTION_CONTINUE_SEARCH: i32 = 0;

const EXCEPTION_ACCESS_VIOLATION: u32 = 0xC000_0005;
const EXCEPTION_ILLEGAL_INSTRUCTION: u32 = 0xC000_001D;
const EXCEPTION_INT_DIVIDE_BY_ZERO: u32 = 0xC000_0094;
const EXCEPTION_STACK_OVERFLOW: u32 = 0xC000_00FD;

const FILE_APPEND_DATA: u32 = 0x0000_0004;
const FILE_SHARE_READ: u32 = 0x0000_0001;
const FILE_SHARE_WRITE: u32 = 0x0000_0002;
const OPEN_ALWAYS: u32 = 4;
const FILE_ATTRIBUTE_NORMAL: u32 = 0x0000_0080;

const EXCEPTION_RECORD = extern struct {
    ExceptionCode: u32,
    ExceptionFlags: u32,
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ExceptionAddress: ?*anyopaque,
    NumberParameters: u32,
    ExceptionInformation: [15]usize,
};

const EXCEPTION_POINTERS = extern struct {
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ContextRecord: ?*anyopaque,
};

const UnhandledExceptionFilterFn = *const fn (*EXCEPTION_POINTERS) callconv(.winapi) i32;

extern "kernel32" fn SetUnhandledExceptionFilter(
    lpTopLevelExceptionFilter: ?UnhandledExceptionFilterFn,
) callconv(.winapi) ?UnhandledExceptionFilterFn;
extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?windows.HANDLE,
) callconv(.winapi) windows.HANDLE;
extern "kernel32" fn WriteFile(
    hFile: windows.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: ?*u32,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) c_int;

var g_log_path: safety.BoundedBuf(512) = safety.BoundedBuf(512).init();
var g_log_path_w: [513]u16 = [_]u16{0} ** 513;
var g_log_path_w_len: usize = 0;
var g_installed = std.atomic.Value(bool).init(false);
var g_ready = std.atomic.Value(bool).init(false);
var g_in_handler = std.atomic.Value(bool).init(false);

fn exceptionLabel(code: u32) ?[]const u8 {
    return switch (code) {
        EXCEPTION_ACCESS_VIOLATION => "EXCEPTION_ACCESS_VIOLATION",
        EXCEPTION_ILLEGAL_INSTRUCTION => "EXCEPTION_ILLEGAL_INSTRUCTION",
        EXCEPTION_INT_DIVIDE_BY_ZERO => "EXCEPTION_INT_DIVIDE_BY_ZERO",
        EXCEPTION_STACK_OVERFLOW => "EXCEPTION_STACK_OVERFLOW",
        else => null,
    };
}

fn appendHexU64(buf: *safety.BoundedBuf(256), val: u64) void {
    const hex_digits = "0123456789ABCDEF";
    buf.appendSlice("0x") catch return;
    var shift: u6 = 60;
    while (true) {
        const nibble: usize = @intCast((val >> shift) & 0xF);
        buf.appendByte(hex_digits[nibble]) catch return;
        if (shift == 0) break;
        shift -= 4;
    }
}

fn unhandledCrashFilter(exc_ptrs: *EXCEPTION_POINTERS) callconv(.winapi) i32 {
    if (g_in_handler.swap(true, .acq_rel)) return EXCEPTION_CONTINUE_SEARCH;
    defer g_in_handler.store(false, .release);

    const rec = exc_ptrs.ExceptionRecord orelse return EXCEPTION_CONTINUE_SEARCH;
    const label = exceptionLabel(rec.ExceptionCode) orelse return EXCEPTION_CONTINUE_SEARCH;

    if (g_log_path_w_len > 0) {
        var msg = safety.BoundedBuf(256).init();
        msg.appendSlice("z-runtime crash: ") catch {};
        msg.appendSlice(label) catch {};
        msg.appendSlice(" addr=") catch {};
        const addr_int: u64 = if (rec.ExceptionAddress) |p| @intFromPtr(p) else 0;
        appendHexU64(&msg, addr_int);
        msg.appendByte('\n') catch {};

        const path_w: [*:0]const u16 = g_log_path_w[0..g_log_path_w_len :0].ptr;
        const h = CreateFileW(
            path_w,
            FILE_APPEND_DATA,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            null,
            OPEN_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            null,
        );
        if (h != windows.INVALID_HANDLE_VALUE) {
            const slice = msg.slice();
            var written: u32 = 0;
            _ = WriteFile(h, slice.ptr, @intCast(slice.len), &written, null);
            windows.CloseHandle(h);
        }
    }

    return EXCEPTION_CONTINUE_SEARCH;
}

/// Installs a Windows Unhandled Exception Filter that records fatal crash headers to `log_path`.
pub fn installCrashHandler(log_path: []const u8) !void {
    const path_copy = safety.BoundedBuf(512).fromCStrSlice(log_path) catch |err| switch (err) {
        error.InvalidInput => return error.InvalidPath,
        error.BufferOverflow => return error.PathTooLong,
    };
    var wide_buf: [513]u16 = [_]u16{0} ** 513;
    const wide_len = try std.unicode.utf8ToUtf16Le(wide_buf[0..512], path_copy.slice());
    wide_buf[wide_len] = 0;

    if (g_installed.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        return;
    }

    g_log_path = path_copy;
    g_log_path_w = wide_buf;
    g_log_path_w_len = wide_len;

    _ = SetUnhandledExceptionFilter(unhandledCrashFilter);
    g_ready.store(true, .release);
}

/// Returns `true` if `installCrashHandler` has succeeded in this process.
pub fn isCrashHandlerInstalled() bool {
    return g_ready.load(.acquire);
}
