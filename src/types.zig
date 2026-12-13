//! Shared OS-agnostic data types, error sets, and comptime ABI proofs.

const safety = @import("safety.zig");

/// Portable file metadata returned by `fs.statFd` and `fs.statPath`.
/// Eliminates architecture-specific kernel `stat` structs (e.g. x86_64-only
/// `KernelStat` on Linux).
pub const FileStat = extern struct {
    size: u64 = 0,
    mode: u32 = 0,
    is_regular: bool = false,
    is_dir: bool = false,
    is_symlink: bool = false,
    _pad: u8 = 0,
};

/// Memory page protection flags for `mem.protect`.
pub const Protection = packed struct(u8) {
    read: bool = false,
    write: bool = false,
    exec: bool = false,
    _pad: u5 = 0,

    pub const none: Protection = .{};
    pub const read_only: Protection = .{ .read = true };
    pub const read_write: Protection = .{ .read = true, .write = true };
    pub const read_exec: Protection = .{ .read = true, .exec = true };
};

/// Directory entry kind for `fs.readDir`.
pub const DirEntryKind = enum(u8) {
    file = 0,
    directory = 1,
    symlink = 2,
    other = 3,
};

/// Directory entry returned by `fs.readDir`. Owned by the caller's allocator
/// and freed via `fs.freeDirEntries`.
pub const DirEntry = struct {
    name: []u8,
    kind: DirEntryKind,
};

/// Log severity levels for `log`.
pub const LogLevel = enum(u8) {
    debug = 0,
    info = 1,
    warn = 2,
    err = 3,

    pub fn tag(self: LogLevel) []const u8 {
        return switch (self) {
            .debug => "DEBUG",
            .info => "INFO",
            .warn => "WARN",
            .err => "ERROR",
        };
    }
};

/// OS-neutral logical keyboard codes mapped from Linux evdev, macOS Carbon VK,
/// and Windows Win32 VK scancodes.
pub const KeyCode = enum(u16) {
    unknown = 0,

    // Control / navigation
    escape,
    enter,
    tab,
    backspace,
    space,
    delete,
    insert,
    home,
    end,
    page_up,
    page_down,
    arrow_left,
    arrow_right,
    arrow_up,
    arrow_down,

    // Modifiers
    left_shift,
    right_shift,
    left_ctrl,
    right_ctrl,
    left_alt,
    right_alt,
    left_super,
    right_super,

    // Letters
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,

    // Digits
    digit_0,
    digit_1,
    digit_2,
    digit_3,
    digit_4,
    digit_5,
    digit_6,
    digit_7,
    digit_8,
    digit_9,

    // Function keys
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,

    // Punctuation
    minus,
    equal,
    left_bracket,
    right_bracket,
    backslash,
    semicolon,
    apostrophe,
    grave,
    comma,
    period,
    slash,
};

// Comptime memory-safety proofs for all shared POD / ABI types.
comptime {
    safety.assertPod(FileStat);
    safety.assertFfiSize(FileStat, 16);
    safety.assertPod(Protection);
    safety.assertFfiSize(Protection, 1);
    safety.assertPod(DirEntryKind);
    safety.assertPod(LogLevel);
    safety.assertPod(KeyCode);
    safety.assertFfiSize(KeyCode, 2);
}
