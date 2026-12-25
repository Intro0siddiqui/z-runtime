const std = @import("std");
const linux = std.os.linux;

pub const EventMask = packed struct(u32) {
    readable: bool = false,
    writable: bool = false,
    err: bool = false,
    hangup: bool = false,
    _pad: u28 = 0,

    pub fn toU32(self: EventMask) u32 {
        return @bitCast(self);
    }

    pub fn fromU32(v: u32) EventMask {
        return @bitCast(v);
    }
};

pub const ReadyEvent = extern struct {
    token: u64,
    fd: i32,
    events: u32,
};

const WAKE_TOKEN: u64 = std.math.maxInt(u64);

const FdRecord = struct {
    fd: i32,
    token: u64,
};

/// Linux epoll + eventfd reactor with zero GLib dependency.
pub const Backend = struct {
    allocator: std.mem.Allocator,
    epfd: i32,
    wake_fd: i32,
    fds: std.AutoHashMapUnmanaged(u64, i32) = .{},

    pub fn init(allocator: std.mem.Allocator) !Backend {
        const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        if (linux.errno(ep_rc) != .SUCCESS) return error.EpollCreateFailed;
        const epfd: i32 = @intCast(ep_rc);
        errdefer _ = linux.close(epfd);

        const efd_rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(efd_rc) != .SUCCESS) return error.EventfdCreateFailed;
        const wake_fd: i32 = @intCast(efd_rc);
        errdefer _ = linux.close(wake_fd);

        var ev = linux.epoll_event{
            .events = linux.EPOLL.IN,
            .data = .{ .u64 = WAKE_TOKEN },
        };
        const ctl_rc = linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, wake_fd, &ev);
        if (linux.errno(ctl_rc) != .SUCCESS) return error.EpollCtlFailed;

        return .{
            .allocator = allocator,
            .epfd = epfd,
            .wake_fd = wake_fd,
        };
    }

    pub fn deinit(self: *Backend) void {
        self.fds.deinit(self.allocator);
        _ = linux.close(self.wake_fd);
        _ = linux.close(self.epfd);
    }

    pub fn wake(self: *const Backend) bool {
        var val: u64 = 1;
        while (true) {
            const rc = linux.write(self.wake_fd, std.mem.asBytes(&val).ptr, @sizeOf(u64));
            const err = linux.errno(rc);
            if (err == .SUCCESS or err == .AGAIN) return true;
            if (err == .INTR) continue;
            const Log = struct {
                var logged: std.atomic.Value(bool) = .init(false);
            };
            if (!Log.logged.swap(true, .monotonic)) {
                std.debug.print("[z-runtime] linux_epoll.wake failed: wake_fd={d} errno={s}\n", .{ self.wake_fd, @tagName(err) });
            }
            return false;
        }
    }

    fn maskToEpoll(mask: EventMask) u32 {
        var out: u32 = 0;
        if (mask.readable) out |= linux.EPOLL.IN;
        if (mask.writable) out |= linux.EPOLL.OUT;
        return out;
    }

    fn epollToMask(ev: u32) EventMask {
        return .{
            .readable = (ev & linux.EPOLL.IN) != 0,
            .writable = (ev & linux.EPOLL.OUT) != 0,
            .err = (ev & linux.EPOLL.ERR) != 0,
            .hangup = (ev & (linux.EPOLL.HUP | linux.EPOLL.RDHUP)) != 0,
        };
    }

    pub fn addFd(self: *Backend, fd: i32, token: u64, interest: EventMask) !void {
        if (token == WAKE_TOKEN) return error.ReservedToken;
        try self.fds.put(self.allocator, token, fd);
        errdefer _ = self.fds.remove(token);

        var ev = linux.epoll_event{
            .events = maskToEpoll(interest),
            .data = .{ .u64 = token },
        };
        const rc = linux.epoll_ctl(self.epfd, linux.EPOLL.CTL_ADD, fd, &ev);
        if (linux.errno(rc) != .SUCCESS) return error.EpollCtlFailed;
    }

    pub fn modFd(self: *Backend, fd: i32, token: u64, interest: EventMask) !void {
        if (token == WAKE_TOKEN) return error.ReservedToken;
        try self.fds.put(self.allocator, token, fd);
        var ev = linux.epoll_event{
            .events = maskToEpoll(interest),
            .data = .{ .u64 = token },
        };
        const rc = linux.epoll_ctl(self.epfd, linux.EPOLL.CTL_MOD, fd, &ev);
        if (linux.errno(rc) != .SUCCESS) return error.EpollCtlFailed;
    }

    pub fn removeFd(self: *Backend, fd: i32) !void {
        var it = self.fds.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* == fd) {
                _ = self.fds.remove(entry.key_ptr.*);
                break;
            }
        }
        const rc = linux.epoll_ctl(self.epfd, linux.EPOLL.CTL_DEL, fd, null);
        if (linux.errno(rc) != .SUCCESS) return error.EpollCtlFailed;
    }

    fn drainWake(self: *Backend) void {
        var buf: u64 = 0;
        while (true) {
            const rc = linux.read(self.wake_fd, std.mem.asBytes(&buf).ptr, @sizeOf(u64));
            if (linux.errno(rc) != .SUCCESS) break;
        }
    }

    pub fn wait(self: *Backend, out_events: []ReadyEvent, timeout_ms: i32) !usize {
        var raw_buf: [64]linux.epoll_event = undefined;
        const cap = @min(raw_buf.len, @max(out_events.len, 1));

        while (true) {
            const rc = linux.epoll_wait(self.epfd, &raw_buf, @intCast(cap), timeout_ms);
            const err = linux.errno(rc);
            if (err == .INTR) continue;
            if (err != .SUCCESS) return error.EpollWaitFailed;

            const n: usize = @intCast(rc);
            var written: usize = 0;
            for (raw_buf[0..n]) |ev| {
                if (ev.data.u64 == WAKE_TOKEN) {
                    self.drainWake();
                    continue;
                }
                if (written < out_events.len) {
                    const fd = self.fds.get(ev.data.u64) orelse -1;
                    out_events[written] = .{
                        .token = ev.data.u64,
                        .fd = fd,
                        .events = epollToMask(ev.events).toU32(),
                    };
                    written += 1;
                }
            }
            return written;
        }
    }
};
