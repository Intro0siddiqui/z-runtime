//! macOS native file picker backend via runtime-loaded AppKit (`NSOpenPanel`)
//! and Objective-C runtime (`libobjc.A.dylib`). Zero macOS SDK headers required.

const std = @import("std");
const dialog = @import("../../dialog.zig");
const dynlib = @import("../../dynlib.zig");

pub const Error = error{
    Unsupported,
    InvalidInput,
    OutOfMemory,
};

const ObjcGetClassFn = *const fn ([*:0]const u8) callconv(.c) ?*anyopaque;
const SelRegisterNameFn = *const fn ([*:0]const u8) callconv(.c) ?*anyopaque;

const MsgSend0 = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque;
const MsgSendVoid = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void;
const MsgSendBool = *const fn (?*anyopaque, ?*anyopaque, i8) callconv(.c) void;
const MsgSendRetBool = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) i8;
const MsgSendPtr = *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) void;
const MsgSendStr = *const fn (?*anyopaque, ?*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque;
const MsgSendModal = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) isize;
const MsgSendUsize = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) usize;
const MsgSendAtIndex = *const fn (?*anyopaque, ?*anyopaque, usize) callconv(.c) ?*anyopaque;
const MsgSendCStr = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?[*:0]const u8;

const NSModalResponseOK: isize = 1;

pub fn openFile(allocator: std.mem.Allocator, opts: dialog.OpenFileOptions) Error!dialog.OpenFileResult {
    if (std.mem.indexOfScalar(u8, opts.title, 0) != null) return error.InvalidInput;

    var objc_lib = dynlib.Library.open("/usr/lib/libobjc.A.dylib") catch return error.Unsupported;
    defer objc_lib.close();

    var appkit_lib = dynlib.Library.open("/System/Library/Frameworks/AppKit.framework/AppKit") catch return error.Unsupported;
    defer appkit_lib.close();

    const objc_getClass = objc_lib.lookup(ObjcGetClassFn, "objc_getClass") orelse return error.Unsupported;
    const sel_registerName = objc_lib.lookup(SelRegisterNameFn, "sel_registerName") orelse return error.Unsupported;
    const msg_send_raw = objc_lib.lookup(*const anyopaque, "objc_msgSend") orelse return error.Unsupported;

    const send0: MsgSend0 = @ptrCast(@alignCast(msg_send_raw));
    const sendVoid: MsgSendVoid = @ptrCast(@alignCast(msg_send_raw));
    const sendBool: MsgSendBool = @ptrCast(@alignCast(msg_send_raw));
    const sendRetBool: MsgSendRetBool = @ptrCast(@alignCast(msg_send_raw));
    const sendPtr: MsgSendPtr = @ptrCast(@alignCast(msg_send_raw));
    const sendStr: MsgSendStr = @ptrCast(@alignCast(msg_send_raw));
    const sendModal: MsgSendModal = @ptrCast(@alignCast(msg_send_raw));
    const sendUsize: MsgSendUsize = @ptrCast(@alignCast(msg_send_raw));
    const sendAtIndex: MsgSendAtIndex = @ptrCast(@alignCast(msg_send_raw));
    const sendCStr: MsgSendCStr = @ptrCast(@alignCast(msg_send_raw));

    // AppKit UI must only be invoked on the main thread.
    const cls_thread = objc_getClass("NSThread") orelse return error.Unsupported;
    const sel_isMainThread = sel_registerName("isMainThread") orelse return error.Unsupported;
    if (sendRetBool(cls_thread, sel_isMainThread) == 0) {
        return error.Unsupported;
    }

    const cls_pool = objc_getClass("NSAutoreleasePool") orelse return error.Unsupported;
    const sel_alloc = sel_registerName("alloc") orelse return error.Unsupported;
    const sel_init = sel_registerName("init") orelse return error.Unsupported;
    const sel_drain = sel_registerName("drain") orelse return error.Unsupported;

    const pool_alloc = send0(cls_pool, sel_alloc) orelse return error.OutOfMemory;
    const pool = send0(pool_alloc, sel_init) orelse return error.OutOfMemory;
    defer sendVoid(pool, sel_drain);

    // Ensure NSApplication is initialized before creating NSOpenPanel.
    const cls_app = objc_getClass("NSApplication") orelse return error.Unsupported;
    const sel_sharedApp = sel_registerName("sharedApplication") orelse return error.Unsupported;
    _ = send0(cls_app, sel_sharedApp) orelse return error.Unsupported;

    const cls_panel = objc_getClass("NSOpenPanel") orelse return error.Unsupported;
    const cls_string = objc_getClass("NSString") orelse return error.Unsupported;

    const sel_openPanel = sel_registerName("openPanel") orelse return error.Unsupported;
    const sel_setMultiple = sel_registerName("setAllowsMultipleSelection:") orelse return error.Unsupported;
    const sel_setCanChooseDirs = sel_registerName("setCanChooseDirectories:") orelse return error.Unsupported;
    const sel_setCanChooseFiles = sel_registerName("setCanChooseFiles:") orelse return error.Unsupported;
    const sel_setTitle = sel_registerName("setTitle:") orelse return error.Unsupported;
    const sel_stringWithUTF8 = sel_registerName("stringWithUTF8String:") orelse return error.Unsupported;
    const sel_runModal = sel_registerName("runModal") orelse return error.Unsupported;
    const sel_URLs = sel_registerName("URLs") orelse return error.Unsupported;
    const sel_count = sel_registerName("count") orelse return error.Unsupported;
    const sel_objectAtIndex = sel_registerName("objectAtIndex:") orelse return error.Unsupported;
    const sel_path = sel_registerName("path") orelse return error.Unsupported;
    const sel_UTF8String = sel_registerName("UTF8String") orelse return error.Unsupported;

    const panel = send0(cls_panel, sel_openPanel) orelse return error.Unsupported;
    sendBool(panel, sel_setMultiple, if (opts.multiple) 1 else 0);
    sendBool(panel, sel_setCanChooseDirs, if (opts.directory) 1 else 0);
    sendBool(panel, sel_setCanChooseFiles, if (opts.directory) 0 else 1);

    const title_z = try dupeZ(allocator, opts.title);
    defer allocator.free(title_z);
    if (sendStr(cls_string, sel_stringWithUTF8, title_z.ptr)) |ns_title| {
        sendPtr(panel, sel_setTitle, ns_title);
    }

    const modal_res = sendModal(panel, sel_runModal);
    if (modal_res != NSModalResponseOK) {
        return .{ .cancelled = true, .paths = &.{} };
    }

    const urls = send0(panel, sel_URLs) orelse return .{ .cancelled = false, .paths = &.{} };
    const count = sendUsize(urls, sel_count);

    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |p| allocator.free(p);
        list.deinit(allocator);
    }

    var i: usize = 0;
    while (i < count) : (i += 1) {
        const url = sendAtIndex(urls, sel_objectAtIndex, i) orelse continue;
        const ns_path = send0(url, sel_path) orelse continue;
        const cstr = sendCStr(ns_path, sel_UTF8String) orelse continue;
        const slice = std.mem.span(cstr);
        const duped = try allocator.dupe(u8, slice);
        errdefer allocator.free(duped);
        try list.append(allocator, duped);
    }

    return .{ .cancelled = false, .paths = try list.toOwnedSlice(allocator) };
}

/// Zig 0.17 removed `Allocator.dupeZ`; duplicate `s` with a trailing NUL.
fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const dup = try allocator.dupe(u8, s);
    defer allocator.free(dup);
    const z = try allocator.alloc(u8, dup.len + 1);
    @memcpy(z[0..dup.len], dup);
    z[dup.len] = 0;
    return z[0..dup.len :0];
}
