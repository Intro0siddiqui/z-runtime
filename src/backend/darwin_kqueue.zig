const std = @import("std");
const linux_epoll = @import("linux_epoll.zig");

pub const EventMask = linux_epoll.EventMask;
pub const ReadyEvent = linux_epoll.ReadyEvent;

const WAKE_IDENT: usize = 0x5A52_5741; // "ZRWA"

/// macOS / BSD kqueue + EVFILT_USER reactor backend.
pub const Backend = struct {
    allocator: std.mem.Allocator,
    kq: i32,
    tokens: std.AutoHashMapUnmanaged(i32, u64) = .{},

    pub fn init(allocator: std.mem.Allocator) !Backend {
        const kq = std.c.kqueue();
        if (kq < 0) return error.KqueueCreateFailed;
        errdefer _ = std.c.close(kq);

        var reg = [1]std.c.Kevent{.{
            .ident = WAKE_IDENT,
            .filter = std.c.EVFILT.USER,
            .flags = std.c.EV.ADD | std.c.EV.CLEAR,
            .fflags = 0,
            .data = 0,
            .udata = 0,
        }};
        if (std.c.kevent(kq, &reg, 1, &reg, 0, null) < 0) {
            return error.KeventRegisterFailed;
        }

        return .{
            .allocator = allocator,
            .kq = kq,
        };
    }

    pub fn deinit(self: *Backend) void {
        self.tokens.deinit(self.allocator);
        _ = std.c.close(self.kq);
    }

    pub fn wake(self: *const Backend) bool {
        var trig = [1]std.c.Kevent{.{
            .ident = WAKE_IDENT,
            .filter = std.c.EVFILT.USER,
            .flags = 0,
            .fflags = std.c.NOTE.TRIGGER,
            .data = 0,
            .udata = 0,
        }};
        return std.c.kevent(self.kq, &trig, 1, &trig, 0, null) >= 0;
    }

    pub fn addFd(self: *Backend, fd: i32, token: u64, interest: EventMask) !void {
        if (fd < 0) return error.InvalidFd;
        try self.tokens.put(self.allocator, fd, token);
        errdefer _ = self.tokens.remove(fd);

        var changes: [2]std.c.Kevent = undefined;
        var count: usize = 0;
        if (interest.readable) {
            changes[count] = .{
                .ident = @intCast(fd),
                .filter = std.c.EVFILT.READ,
                .flags = std.c.EV.ADD | std.c.EV.ENABLE,
                .fflags = 0,
                .data = 0,
                .udata = @intCast(token),
            };
            count += 1;
        }
        if (interest.writable) {
            changes[count] = .{
                .ident = @intCast(fd),
                .filter = std.c.EVFILT.WRITE,
                .flags = std.c.EV.ADD | std.c.EV.ENABLE,
                .fflags = 0,
                .data = 0,
                .udata = @intCast(token),
            };
            count += 1;
        }
        if (count > 0) {
            if (std.c.kevent(self.kq, &changes, @intCast(count), &changes, 0, null) < 0) {
                return error.KeventRegisterFailed;
            }
        }
    }

    pub fn modFd(self: *Backend, fd: i32, token: u64, interest: EventMask) !void {
        if (fd < 0) return error.InvalidFd;
        _ = self.removeFd(fd) catch {};
        try self.addFd(fd, token, interest);
    }

    pub fn removeFd(self: *Backend, fd: i32) !void {
        if (fd < 0) return error.InvalidFd;
        _ = self.tokens.remove(fd);
        var changes = [2]std.c.Kevent{
            .{
                .ident = @intCast(fd),
                .filter = std.c.EVFILT.READ,
                .flags = std.c.EV.DELETE,
                .fflags = 0,
                .data = 0,
                .udata = 0,
            },
            .{
                .ident = @intCast(fd),
                .filter = std.c.EVFILT.WRITE,
                .flags = std.c.EV.DELETE,
                .fflags = 0,
                .data = 0,
                .udata = 0,
            },
        };
        _ = std.c.kevent(self.kq, &changes, 2, &changes, 0, null);
    }

    pub fn wait(self: *Backend, out_events: []ReadyEvent, timeout_ms: i32) !usize {
        var raw_buf: [64]std.c.Kevent = undefined;
        const cap = @min(raw_buf.len, @max(out_events.len, 1));

        var ts: std.c.timespec = undefined;
        const ts_ptr: ?*const std.c.timespec = if (timeout_ms < 0) null else blk: {
            ts = .{
                .sec = @divTrunc(timeout_ms, 1000),
                .nsec = @as(isize, @rem(timeout_ms, 1000)) * 1_000_000,
            };
            break :blk &ts;
        };

        const rc = std.c.kevent(self.kq, &raw_buf, 0, &raw_buf, @intCast(cap), ts_ptr);
        if (rc < 0) return error.KeventWaitFailed;

        const n: usize = @intCast(rc);
        var written: usize = 0;
        for (raw_buf[0..n]) |ev| {
            if (ev.filter == std.c.EVFILT.USER and ev.ident == WAKE_IDENT) continue;
            if (written < out_events.len) {
                const mask = EventMask{
                    .readable = ev.filter == std.c.EVFILT.READ,
                    .writable = ev.filter == std.c.EVFILT.WRITE,
                    .err = (ev.flags & std.c.EV.ERROR) != 0,
                    .hangup = (ev.flags & std.c.EV.EOF) != 0,
                };
                out_events[written] = .{
                    .token = @intCast(ev.udata),
                    .fd = @intCast(ev.ident),
                    .events = mask.toU32(),
                };
                written += 1;
            }
        }
        return written;
    }
};
