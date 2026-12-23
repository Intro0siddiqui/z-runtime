//! Shared OS-agnostic data types, error sets, and comptime ABI proofs.

const std = @import("std");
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

/// Callback signature for allocation-free `fs.listDir`.
/// `name` is valid only for the duration of the callback call.
/// Return `false` to stop iteration early.
pub const DirEntryCallback = *const fn (ctx: ?*anyopaque, name: []const u8, is_dir: bool, is_symlink: bool) bool;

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

/// Child process termination classification.
pub const ExitKind = enum(u8) {
    exited = 0,
    signaled = 1,
    unknown = 2,
};

/// Decoded cross-platform child process exit status.
pub const ExitStatus = struct {
    kind: ExitKind,
    code: i32,

    /// Decodes a POSIX `waitpid(2)` status word (`wstatus`).
    pub fn decodePosixWaitStatus(wstatus: i32) ExitStatus {
        const raw: u32 = @bitCast(wstatus);
        const termsig: u32 = raw & 0x7f;
        if (termsig == 0) {
            return .{
                .kind = .exited,
                .code = @intCast((raw >> 8) & 0xff),
            };
        }
        if (termsig != 0x7f) {
            return .{
                .kind = .signaled,
                .code = @intCast(termsig),
            };
        }
        return .{
            .kind = .unknown,
            .code = wstatus,
        };
    }

    /// Decodes a Windows `GetExitCodeProcess` exit code (`DWORD`).
    pub fn decodeWindowsExitCode(exit_code: u32) ExitStatus {
        return .{
            .kind = .exited,
            .code = @bitCast(exit_code),
        };
    }
};

/// State returned by a non-blocking or timed pipe read poll.
pub const PipePollState = enum(u8) {
    pending = 0,
    ready = 1,
    eof = 2,
};

/// Result of `process.pollReadPipe`.
pub const PipePollResult = struct {
    state: PipePollState,
    bytes_read: usize,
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
    safety.assertPod(ExitKind);
    safety.assertFfiSize(ExitKind, 1);
    safety.assertNoPointers(ExitStatus);
    safety.assertPod(PipePollState);
    safety.assertFfiSize(PipePollState, 1);
    safety.assertNoPointers(PipePollResult);
    safety.assertPod(KeyCode);
    safety.assertFfiSize(KeyCode, 2);
}

test "ExitStatus: decodePosixWaitStatus and decodeWindowsExitCode" {
    // Normal exit 0
    const ok = ExitStatus.decodePosixWaitStatus(0);
    try std.testing.expectEqual(ExitKind.exited, ok.kind);
    try std.testing.expectEqual(@as(i32, 0), ok.code);

    // Normal exit 42 (42 << 8 = 10752)
    const ex42 = ExitStatus.decodePosixWaitStatus(42 << 8);
    try std.testing.expectEqual(ExitKind.exited, ex42.kind);
    try std.testing.expectEqual(@as(i32, 42), ex42.code);

    // Signaled SIGSEGV (11) with core dump bit (0x80)
    const segv = ExitStatus.decodePosixWaitStatus(11 | 0x80);
    try std.testing.expectEqual(ExitKind.signaled, segv.kind);
    try std.testing.expectEqual(@as(i32, 11), segv.code);

    // Signaled SIGSYS (31)
    const sigsys = ExitStatus.decodePosixWaitStatus(31);
    try std.testing.expectEqual(ExitKind.signaled, sigsys.kind);
    try std.testing.expectEqual(@as(i32, 31), sigsys.code);

    // Stopped (0x7f) -> unknown
    const stopped = ExitStatus.decodePosixWaitStatus((19 << 8) | 0x7f);
    try std.testing.expectEqual(ExitKind.unknown, stopped.kind);

    // Windows exit code
    const win = ExitStatus.decodeWindowsExitCode(0xC0000005);
    try std.testing.expectEqual(ExitKind.exited, win.kind);
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0xC0000005))), win.code);
}
