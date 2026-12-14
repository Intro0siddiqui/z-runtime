//! OS-agnostic native file picker dialog contract and RFC 8089 `file://` URI decoder.
//! Dispatches at comptime to `src/os/{linux,macos,windows}/dialog.zig`.

const std = @import("std");
const builtin = @import("builtin");
const safety = @import("safety.zig");

const os_impl = switch (builtin.os.tag) {
    .linux => @import("os/linux/dialog.zig"),
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("os/macos/dialog.zig"),
    .windows => @import("os/windows/dialog.zig"),
    else => @compileError("z-runtime/dialog: unsupported target OS"),
};

pub const OpenFileOptions = struct {
    title: []const u8 = "Open File",
    multiple: bool = false,
    directory: bool = false,
    parent_window: ?[]const u8 = null,
};

pub const OpenFileResult = struct {
    cancelled: bool,
    paths: [][]u8,

    pub fn deinit(self: *OpenFileResult, allocator: std.mem.Allocator) void {
        for (self.paths) |p| {
            allocator.free(p);
        }
        allocator.free(self.paths);
        self.paths = &.{};
    }
};

pub const UriDecodeError = error{
    InvalidUri,
    InvalidPercentEncoding,
    EmbeddedNul,
    OutOfMemory,
};

comptime {
    safety.verifyBackend("dialog", os_impl, &.{"openFile"});
    safety.verifyModule("dialog", @This());
}

/// Opens the platform's native file (or directory) chooser dialog.
pub fn openFile(allocator: std.mem.Allocator, opts: OpenFileOptions) !OpenFileResult {
    return os_impl.openFile(allocator, opts);
}

fn hexNibble(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

/// Pure-Zig RFC 8089 `file://` URI decoder.
/// Supports `file:///...` and `file://localhost/...` (case-insensitive scheme and host),
/// percent-decodes `%XX`, and rejects non-`file://` schemes, non-local authorities,
/// unencoded query/fragment delimiters (`?` / `#`), invalid escapes, and embedded NUL
/// (`%00` or literal `\x00`) bytes.
pub fn percentDecodeFileUri(allocator: std.mem.Allocator, uri: []const u8) UriDecodeError![]u8 {
    const scheme = "file://";
    if (uri.len < scheme.len or !std.ascii.eqlIgnoreCase(uri[0..scheme.len], scheme)) {
        return error.InvalidUri;
    }

    const rest = uri[scheme.len..];
    const path_part: []const u8 = blk: {
        if (rest.len >= 1 and rest[0] == '/') {
            break :blk rest;
        }
        const lh = "localhost";
        if (rest.len > lh.len and std.ascii.eqlIgnoreCase(rest[0..lh.len], lh) and rest[lh.len] == '/') {
            break :blk rest[lh.len..];
        }
        return error.InvalidUri;
    };

    if (std.mem.indexOfAny(u8, path_part, "?#") != null) return error.InvalidUri;

    var out = try allocator.alloc(u8, path_part.len);
    errdefer allocator.free(out);

    var i: usize = 0;
    var out_len: usize = 0;
    while (i < path_part.len) {
        const c = path_part[i];
        if (c == 0) return error.EmbeddedNul;
        if (c == '%') {
            if (i + 2 >= path_part.len) return error.InvalidPercentEncoding;
            const hi = hexNibble(path_part[i + 1]) orelse return error.InvalidPercentEncoding;
            const lo = hexNibble(path_part[i + 2]) orelse return error.InvalidPercentEncoding;
            const decoded: u8 = (hi << 4) | lo;
            if (decoded == 0) return error.EmbeddedNul;
            out[out_len] = decoded;
            out_len += 1;
            i += 3;
        } else {
            out[out_len] = c;
            out_len += 1;
            i += 1;
        }
    }

    if (out_len == out.len) return out;
    const exact = try allocator.dupe(u8, out[0..out_len]);
    allocator.free(out);
    return exact;
}

test "dialog: percentDecodeFileUri valid and invalid cases" {
    const alloc = std.testing.allocator;

    // Spaces and standard path
    {
        const p = try percentDecodeFileUri(alloc, "file:///home/user/My%20Documents/hello%20world.txt");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/home/user/My Documents/hello world.txt", p);
    }

    // Uppercase and mixed-case FILE:// scheme (RFC 3986/8089 case-insensitive)
    {
        const p = try percentDecodeFileUri(alloc, "FILE:///tmp/UpperCase%20Scheme.txt");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/tmp/UpperCase Scheme.txt", p);
    }
    {
        const p = try percentDecodeFileUri(alloc, "FiLe://LOCALHOST/etc/hosts");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/etc/hosts", p);
    }

    // UTF-8 percent-encoded bytes ("café.txt" -> %C3%A9)
    {
        const p = try percentDecodeFileUri(alloc, "file:///tmp/caf%C3%A9%20%E2%9C%93.txt");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/tmp/café ✓.txt", p);
    }

    // file://localhost/ authority (case-insensitive)
    {
        const p = try percentDecodeFileUri(alloc, "file://localhost/var/log/test%2B1.log");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/var/log/test+1.log", p);
    }
    {
        const p = try percentDecodeFileUri(alloc, "file://LOCALHOST/etc/hosts");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/etc/hosts", p);
    }

    // Percent-encoded '?' (%3F) and '#' (%23) are valid filename characters
    {
        const p = try percentDecodeFileUri(alloc, "file:///tmp/a%3Fb%23c.txt");
        defer alloc.free(p);
        try std.testing.expectEqualStrings("/tmp/a?b#c.txt", p);
    }

    // Reject unencoded query (?query) and fragment (#fragment)
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "file:///tmp/a.txt?query=1"));
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "file:///tmp/a.txt#frag"));

    // Reject invalid escapes
    try std.testing.expectError(error.InvalidPercentEncoding, percentDecodeFileUri(alloc, "file:///tmp/bad%ZZfile"));
    try std.testing.expectError(error.InvalidPercentEncoding, percentDecodeFileUri(alloc, "file:///tmp/trunc%2"));
    try std.testing.expectError(error.InvalidPercentEncoding, percentDecodeFileUri(alloc, "file:///tmp/trunc%"));

    // Reject embedded NUL (%00 and literal NUL)
    try std.testing.expectError(error.EmbeddedNul, percentDecodeFileUri(alloc, "file:///tmp/evil%00.txt"));
    try std.testing.expectError(error.EmbeddedNul, percentDecodeFileUri(alloc, "file:///tmp/evil\x00.txt"));

    // Reject non-file:// schemes and remote hosts
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "https://example.com/a.txt"));
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "/tmp/local.txt"));
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "file://remote-host/share/a.txt"));
    try std.testing.expectError(error.InvalidUri, percentDecodeFileUri(alloc, "file://"));
}
