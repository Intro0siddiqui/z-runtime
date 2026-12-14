//! Windows native file picker backend via runtime-loaded `comdlg32.dll` (`GetOpenFileNameW`).
//! Zero extra link-time libraries required.

const std = @import("std");
const dialog = @import("../../dialog.zig");
const dynlib = @import("../../dynlib.zig");

pub const Error = error{
    Unsupported,
    InvalidInput,
    OutOfMemory,
    BufferOverflow,
    DialogFailed,
};

const OFN_EXPLORER: u32 = 0x00080000;
const OFN_FILEMUSTEXIST: u32 = 0x00001000;
const OFN_PATHMUSTEXIST: u32 = 0x00000800;
const OFN_NOCHANGEDIR: u32 = 0x00000008;
const OFN_ALLOWMULTISELECT: u32 = 0x00000200;

const FNERR_BUFFERTOOSMALL: u32 = 0x3003;

const OPENFILENAMEW = extern struct {
    lStructSize: u32,
    hwndOwner: ?*anyopaque = null,
    hInstance: ?*anyopaque = null,
    lpstrFilter: ?[*:0]const u16 = null,
    lpstrCustomFilter: ?[*]u16 = null,
    nMaxCustFilter: u32 = 0,
    nFilterIndex: u32 = 0,
    lpstrFile: [*]u16,
    nMaxFile: u32,
    lpstrFileTitle: ?[*]u16 = null,
    nMaxFileTitle: u32 = 0,
    lpstrInitialDir: ?[*:0]const u16 = null,
    lpstrTitle: ?[*:0]const u16 = null,
    Flags: u32 = 0,
    nFileOffset: u16 = 0,
    nFileExtension: u16 = 0,
    lpstrDefExt: ?[*:0]const u16 = null,
    lCustData: usize = 0,
    lpfnHook: ?*anyopaque = null,
    lpTemplateName: ?[*:0]const u16 = null,
    pvReserved: ?*anyopaque = null,
    dwReserved: u32 = 0,
    FlagsEx: u32 = 0,
};

const GetOpenFileNameWFn = *const fn (*OPENFILENAMEW) callconv(.winapi) c_int;
const CommDlgExtendedErrorFn = *const fn () callconv(.winapi) u32;

/// Parses a `GetOpenFileNameW` (`OFN_EXPLORER`) UTF-16LE output buffer into owned UTF-8 paths.
/// Supports both single selection (`"C:\\dir\\file.txt\0\0"`) and multi-selection
/// (`"C:\\dir\0file1.txt\0file2.txt\0\0"`).
pub fn parseOpenFileNameMultiSelectW(allocator: std.mem.Allocator, buf: []const u16) ![][]u8 {
    if (buf.len == 0 or buf[0] == 0) {
        return allocator.alloc([]u8, 0);
    }

    const first_end = std.mem.indexOfScalar(u16, buf, 0) orelse buf.len;
    const first_utf8 = try std.unicode.utf16LeToUtf8Alloc(allocator, buf[0..first_end]);

    // Single selection: immediately followed by end of buffer or a second NUL.
    if (first_end + 1 >= buf.len or buf[first_end + 1] == 0) {
        var res = allocator.alloc([]u8, 1) catch |err| {
            allocator.free(first_utf8);
            return err;
        };
        res[0] = first_utf8;
        return res;
    }

    // Multi-selection: first token is directory, subsequent NUL-terminated tokens are filenames.
    defer allocator.free(first_utf8);
    const dir_has_sep = first_utf8.len > 0 and (first_utf8[first_utf8.len - 1] == '\\' or first_utf8[first_utf8.len - 1] == '/');

    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |p| allocator.free(p);
        list.deinit(allocator);
    }

    var pos: usize = first_end + 1;
    while (pos < buf.len and buf[pos] != 0) {
        const rel_end = std.mem.indexOfScalarPos(u16, buf, pos, 0) orelse buf.len;
        const name_utf8 = try std.unicode.utf16LeToUtf8Alloc(allocator, buf[pos..rel_end]);
        defer allocator.free(name_utf8);

        const full = if (dir_has_sep)
            try std.mem.concat(allocator, u8, &.{ first_utf8, name_utf8 })
        else
            try std.mem.concat(allocator, u8, &.{ first_utf8, "\\", name_utf8 });
        errdefer allocator.free(full);

        try list.append(allocator, full);
        if (rel_end >= buf.len) break;
        pos = rel_end + 1;
    }

    return list.toOwnedSlice(allocator);
}

pub fn openFile(allocator: std.mem.Allocator, opts: dialog.OpenFileOptions) Error!dialog.OpenFileResult {
    if (opts.directory) return error.Unsupported;
    if (std.mem.indexOfScalar(u8, opts.title, 0) != null) return error.InvalidInput;

    var comdlg = dynlib.Library.open("comdlg32.dll") catch return error.Unsupported;
    defer comdlg.close();

    const get_open_file_name = comdlg.lookup(GetOpenFileNameWFn, "GetOpenFileNameW") orelse return error.Unsupported;
    const comm_dlg_extended_error = comdlg.lookup(CommDlgExtendedErrorFn, "CommDlgExtendedError") orelse return error.Unsupported;

    const title_w = std.unicode.utf8ToUtf16LeAllocZ(allocator, opts.title) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidInput,
    };
    defer allocator.free(title_w);

    const buf_chars: usize = if (opts.multiple) 65536 else 4096;
    const file_buf = try allocator.alloc(u16, buf_chars);
    defer allocator.free(file_buf);
    @memset(file_buf, 0);

    var flags: u32 = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
    if (opts.multiple) flags |= OFN_ALLOWMULTISELECT;

    var ofn = OPENFILENAMEW{
        .lStructSize = @sizeOf(OPENFILENAMEW),
        .lpstrFile = file_buf.ptr,
        .nMaxFile = @intCast(file_buf.len),
        .lpstrTitle = title_w.ptr,
        .Flags = flags,
    };

    if (get_open_file_name(&ofn) == 0) {
        const ext_err = comm_dlg_extended_error();
        return switch (ext_err) {
            0 => .{ .cancelled = true, .paths = &.{} },
            FNERR_BUFFERTOOSMALL => error.BufferOverflow,
            else => error.DialogFailed,
        };
    }

    const paths = parseOpenFileNameMultiSelectW(allocator, file_buf) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidInput,
    };
    return .{ .cancelled = false, .paths = paths };
}

test "windows dialog: parseOpenFileNameMultiSelectW single and multi" {
    const alloc = std.testing.allocator;

    // Single file selection
    const single = [_]u16{ 'C', ':', '\\', 'a', '.', 't', 'x', 't', 0, 0 };
    const single_paths = try parseOpenFileNameMultiSelectW(alloc, &single);
    defer {
        for (single_paths) |p| alloc.free(p);
        alloc.free(single_paths);
    }
    try std.testing.expectEqual(@as(usize, 1), single_paths.len);
    try std.testing.expectEqualStrings("C:\\a.txt", single_paths[0]);

    // Multi file selection
    const multi = [_]u16{
        'C', ':', '\\', 'd', 'i', 'r', 0,
        'a', '.', 't', 'x', 't', 0,
        'b', '.', 't', 'x', 't', 0,
        0,
    };
    const multi_paths = try parseOpenFileNameMultiSelectW(alloc, &multi);
    defer {
        for (multi_paths) |p| alloc.free(p);
        alloc.free(multi_paths);
    }
    try std.testing.expectEqual(@as(usize, 2), multi_paths.len);
    try std.testing.expectEqualStrings("C:\\dir\\a.txt", multi_paths[0]);
    try std.testing.expectEqualStrings("C:\\dir\\b.txt", multi_paths[1]);
}
