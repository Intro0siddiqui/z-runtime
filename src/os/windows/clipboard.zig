//! Windows clipboard backend using Win32 `CF_TEXT` clipboard APIs.

const std = @import("std");

pub const Error = error{
    BufferTooSmall,
    ClipboardEmpty,
    ClipboardUnavailable,
    OutOfMemory,
};

const CF_TEXT: u32 = 1;
const GMEM_MOVEABLE: u32 = 0x0002;

extern "user32" fn OpenClipboard(hWndNewOwner: ?*anyopaque) callconv(.winapi) c_int;
extern "user32" fn CloseClipboard() callconv(.winapi) c_int;
extern "user32" fn EmptyClipboard() callconv(.winapi) c_int;
extern "user32" fn GetClipboardData(uFormat: u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn SetClipboardData(uFormat: u32, hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;

extern "kernel32" fn GlobalAlloc(uFlags: u32, dwBytes: usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalFree(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalLock(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(hMem: ?*anyopaque) callconv(.winapi) c_int;

/// Reads text from the Windows clipboard (`CF_TEXT`) into `out_buf`.
pub fn readText(out_buf: []u8) Error![]const u8 {
    if (OpenClipboard(null) == 0) return error.ClipboardUnavailable;
    defer _ = CloseClipboard();

    const handle = GetClipboardData(CF_TEXT) orelse return error.ClipboardEmpty;
    const raw_ptr = GlobalLock(handle) orelse return error.ClipboardUnavailable;
    defer _ = GlobalUnlock(handle);

    const cstr: [*:0]const u8 = @ptrCast(raw_ptr);
    const text = std.mem.span(cstr);
    if (text.len == 0) return error.ClipboardEmpty;
    if (text.len > out_buf.len) return error.BufferTooSmall;
    @memcpy(out_buf[0..text.len], text);
    return out_buf[0..text.len];
}

/// Writes text to the Windows clipboard (`CF_TEXT`).
pub fn writeText(text: []const u8) Error!void {
    if (OpenClipboard(null) == 0) return error.ClipboardUnavailable;
    defer _ = CloseClipboard();

    if (EmptyClipboard() == 0) return error.ClipboardUnavailable;

    if (text.len == std.math.maxInt(usize)) return error.OutOfMemory;
    const alloc_len = text.len + 1;
    const hmem = GlobalAlloc(GMEM_MOVEABLE, alloc_len) orelse return error.OutOfMemory;
    const raw_dst = GlobalLock(hmem) orelse {
        _ = GlobalFree(hmem);
        return error.OutOfMemory;
    };
    const dst: [*]u8 = @ptrCast(raw_dst);
    const copy_len = @min(text.len, alloc_len - 1);
    if (copy_len > 0) @memcpy(dst[0..copy_len], text[0..copy_len]);
    dst[copy_len] = 0;
    _ = GlobalUnlock(hmem);

    // On success, the clipboard takes ownership of `hmem`.
    if (SetClipboardData(CF_TEXT, hmem) == null) {
        _ = GlobalFree(hmem);
        return error.ClipboardUnavailable;
    }
}
