//! macOS/Darwin clipboard backend using `pbpaste` and `pbcopy` via `pipe` + `fork` + `execvp`.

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

const o_rdwr: c_int = 2;
const f_setfd: c_int = 2;
const fd_cloexec: c_int = 1;

extern "c" fn pipe(fds: *[2]c_int) c_int;
extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
extern "c" fn fork() i32;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn waitpid(child_pid: i32, status: ?*c_int, options: c_int) i32;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn read(fd: c_int, data: [*]u8, count: usize) isize;
extern "c" fn write(fd: c_int, data: [*]const u8, count: usize) isize;

fn createCloexecPipe(fds: *[2]c_int) Error!void {
    if (pipe(fds) < 0) return error.PipeFailed;
    _ = fcntl(fds[0], f_setfd, fd_cloexec);
    _ = fcntl(fds[1], f_setfd, fd_cloexec);
}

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

/// Reads UTF-8 text from the macOS clipboard via `pbpaste`.
pub fn readText(out_buf: []u8) Error![]const u8 {
    const argv: [2]?[*:0]const u8 = .{ "pbpaste", null };

    var fds: [2]c_int = .{ -1, -1 };
    try createCloexecPipe(&fds);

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
        _ = execvp(argv[0].?, @ptrCast(&argv));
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

/// Writes UTF-8 text to the macOS clipboard via `pbcopy`.
pub fn writeText(text: []const u8) Error!void {
    const argv: [2]?[*:0]const u8 = .{ "pbcopy", null };

    var fds: [2]c_int = .{ -1, -1 };
    try createCloexecPipe(&fds);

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
        _ = execvp(argv[0].?, @ptrCast(&argv));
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
