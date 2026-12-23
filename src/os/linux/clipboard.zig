//! Linux clipboard backend using `wl-paste`/`wl-copy` (Wayland) with fallback
//! to `xclip` (X11) via `pipe2(O_CLOEXEC)` + `fork` + `execvp`.

const std = @import("std");
const types = @import("../../types.zig");

pub const Error = error{
    BufferTooSmall,
    ClipboardEmpty,
    ClipboardUnavailable,
    ForkFailed,
    PipeFailed,
    InputOutput,
    WriteFailed,
    Unexpected,
};

const o_cloexec: c_int = 0o2000000;
const o_rdwr: c_int = 2;

extern "c" fn pipe2(fds: *[2]c_int, flags: c_int) c_int;
extern "c" fn fork() i32;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn waitpid(child_pid: i32, status: ?*c_int, options: c_int) i32;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn read(fd: c_int, data: [*]u8, count: usize) isize;
extern "c" fn write(fd: c_int, data: [*]const u8, count: usize) isize;

fn redirectFdToDevNull(target_fd: c_int) void {
    const devnull = open("/dev/null", o_rdwr);
    if (devnull < 0) return;
    _ = dup2(devnull, target_fd);
    if (devnull != target_fd) _ = close(devnull);
}

fn waitChild(child_pid: i32) Error!types.ExitStatus {
    var status: c_int = 0;
    while (true) {
        const waited = waitpid(child_pid, &status, 0);
        if (waited >= 0) break;
        if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
        return error.Unexpected;
    }
    return types.ExitStatus.decodePosixWaitStatus(@as(i32, status));
}

fn readFromCommand(argv: []const [:0]const u8, out_buf: []u8) Error![]const u8 {
    var c_argv: [8]?[*:0]const u8 = @splat(null);
    if (argv.len == 0 or argv.len >= c_argv.len) return error.Unexpected;
    for (argv, 0..) |arg, i| {
        c_argv[i] = arg.ptr;
    }

    var fds: [2]c_int = .{ -1, -1 };
    if (pipe2(&fds, o_cloexec) < 0) return error.PipeFailed;

    const child_pid = fork();
    if (child_pid < 0) {
        _ = close(fds[0]);
        _ = close(fds[1]);
        return error.ForkFailed;
    }

    if (child_pid == 0) {
        _ = dup2(fds[1], 1);
        redirectFdToDevNull(2);
        _ = close(fds[0]);
        _ = close(fds[1]);
        _ = execvp(c_argv[0].?, @ptrCast(&c_argv));
        _exit(127);
    }

    _ = close(fds[1]);

    var total: usize = 0;
    var overflow = false;
    var io_err = false;
    var scratch: [256]u8 = undefined;

    while (true) {
        const n = if (total < out_buf.len)
            read(fds[0], out_buf[total..].ptr, out_buf.len - total)
        else
            read(fds[0], &scratch, scratch.len);

        if (n > 0) {
            if (total < out_buf.len) {
                total += @intCast(n);
            } else {
                overflow = true;
            }
            continue;
        }
        if (n == 0) break;
        if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
        io_err = true;
        break;
    }

    _ = close(fds[0]);
    const exit_status = try waitChild(child_pid);

    if (exit_status.kind != .exited or exit_status.code != 0) {
        return error.ClipboardUnavailable;
    }
    if (io_err) return error.InputOutput;
    if (overflow) return error.BufferTooSmall;
    if (total == 0) return error.ClipboardEmpty;
    return out_buf[0..total];
}

fn writeToCommand(argv: []const [:0]const u8, text: []const u8) Error!void {
    var c_argv: [8]?[*:0]const u8 = @splat(null);
    if (argv.len == 0 or argv.len >= c_argv.len) return error.Unexpected;
    for (argv, 0..) |arg, i| {
        c_argv[i] = arg.ptr;
    }

    var fds: [2]c_int = .{ -1, -1 };
    if (pipe2(&fds, o_cloexec) < 0) return error.PipeFailed;

    const child_pid = fork();
    if (child_pid < 0) {
        _ = close(fds[0]);
        _ = close(fds[1]);
        return error.ForkFailed;
    }

    if (child_pid == 0) {
        _ = dup2(fds[0], 0);
        redirectFdToDevNull(1);
        redirectFdToDevNull(2);
        _ = close(fds[0]);
        _ = close(fds[1]);
        _ = execvp(c_argv[0].?, @ptrCast(&c_argv));
        _exit(127);
    }

    _ = close(fds[0]);

    var written: usize = 0;
    var write_failed = false;
    while (written < text.len) {
        const n = write(fds[1], text[written..].ptr, text.len - written);
        if (n > 0) {
            written += @intCast(n);
            continue;
        }
        if (n == 0) {
            write_failed = true;
            break;
        }
        const err_no = std.c._errno().*;
        if (err_no == @backingInt(std.c.E.INTR)) continue;
        write_failed = true;
        break;
    }

    _ = close(fds[1]);
    const exit_status = try waitChild(child_pid);

    if (exit_status.kind != .exited or exit_status.code != 0) {
        return error.ClipboardUnavailable;
    }
    if (write_failed) return error.WriteFailed;
}

/// Reads UTF-8 text from the clipboard via `wl-paste --no-newline`, falling back
/// to `xclip -o -selection clipboard`.
pub fn readText(out_buf: []u8) Error![]const u8 {
    return readFromCommand(&.{ "wl-paste", "--no-newline" }, out_buf) catch |err| switch (err) {
        error.ClipboardUnavailable => readFromCommand(&.{ "xclip", "-o", "-selection", "clipboard" }, out_buf),
        else => err,
    };
}

/// Writes UTF-8 text to the clipboard via `wl-copy`, falling back to
/// `xclip -selection clipboard`.
pub fn writeText(text: []const u8) Error!void {
    writeToCommand(&.{"wl-copy"}, text) catch |err| switch (err) {
        error.ClipboardUnavailable => try writeToCommand(&.{ "xclip", "-selection", "clipboard" }, text),
        else => return err,
    };
}
