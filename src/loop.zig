const std = @import("std");
const builtin = @import("builtin");
const clock = @import("clock.zig");
const timer = @import("timer.zig");
const linux_epoll = @import("backend/linux_epoll.zig");

pub const EventMask = linux_epoll.EventMask;
pub const ReadyEvent = linux_epoll.ReadyEvent;
pub const TimerId = timer.TimerId;
pub const TimerCallback = timer.TimerCallback;

const ActiveBackend = switch (builtin.os.tag) {
    .linux => linux_epoll.Backend,
    .macos, .ios, .freebsd, .openbsd, .netbsd, .dragonfly => @import("backend/darwin_kqueue.zig").Backend,
    .windows => @import("backend/windows_poll.zig").Backend,
    else => @compileError("z-runtime: unsupported target OS"),
};

/// Cross-platform OS event loop combining native FD readiness (epoll/kqueue),
/// thread-safe wakeups (eventfd/EVFILT_USER/Win32 Event), and a min-heap timer queue.
pub const Loop = struct {
    allocator: std.mem.Allocator,
    backend: ActiveBackend,
    timers: timer.TimerQueue,
    polling: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn init(allocator: std.mem.Allocator) !Loop {
        return .{
            .allocator = allocator,
            .backend = try ActiveBackend.init(allocator),
            .timers = timer.TimerQueue.init(allocator),
        };
    }

    pub fn deinit(self: *Loop) void {
        self.timers.deinit();
        self.backend.deinit();
    }

    /// Wakes a blocked `poll()` call from another thread.
    pub fn wake(self: *const Loop) bool {
        return self.backend.wake();
    }

    pub fn addFd(self: *Loop, fd: i32, token: u64, interest: EventMask) !void {
        return self.backend.addFd(fd, token, interest);
    }

    pub fn modFd(self: *Loop, fd: i32, token: u64, interest: EventMask) !void {
        return self.backend.modFd(fd, token, interest);
    }

    pub fn removeFd(self: *Loop, fd: i32) !void {
        return self.backend.removeFd(fd);
    }

    pub fn addTimer(
        self: *Loop,
        delay_ns: u64,
        interval_ns: u64,
        callback: TimerCallback,
        userdata: ?*anyopaque,
    ) !TimerId {
        const res = try self.timers.scheduleWithEarliest(clock.nowNs(), delay_ns, interval_ns, callback, userdata);
        if (res.became_earliest and self.polling.load(.seq_cst)) {
            if (!self.wake()) {
                std.log.warn("z-runtime: Loop.addTimer failed to wake event loop", .{});
            }
        }
        return res.id;
    }

    pub fn cancelTimer(self: *Loop, id: TimerId) bool {
        return self.timers.cancel(id);
    }

    /// Waits for FD readiness, timer expiry, wake(), or `max_timeout_ms`
    /// (`< 0` = wait indefinitely, `0` = non-blocking), fires any due timers,
    /// and returns the number of ready FD events written to `out_events`.
    pub fn poll(self: *Loop, out_events: []ReadyEvent, max_timeout_ms: i32) !usize {
        self.polling.store(true, .seq_cst);
        defer self.polling.store(false, .seq_cst);
        const now_before = clock.nowNs();
        const effective_timeout_ms = self.timers.computeTimeoutMs(now_before, max_timeout_ms);
        const ready = try self.backend.wait(out_events, effective_timeout_ms);
        _ = self.timers.fireDue(clock.nowNs());
        return ready;
    }
};

test "Loop wake from background thread and pipe readiness" {
    if (builtin.os.tag != .linux) return;

    var loop = try Loop.init(std.testing.allocator);
    defer loop.deinit();

    // 1. Test cross-thread wake()
    const WakeWorker = struct {
        fn run(l: *const Loop) void {
            clock.sleepNs(5 * std.time.ns_per_ms);
            _ = l.wake();
        }
    };
    const t0 = clock.nowNs();
    const thread = try std.Thread.spawn(.{}, WakeWorker.run, .{&loop});
    var events: [8]ReadyEvent = undefined;
    const n_wake = try loop.poll(&events, 500);
    thread.join();
    const elapsed_ms = (clock.nowNs() - t0) / std.time.ns_per_ms;
    try std.testing.expectEqual(@as(usize, 0), n_wake);
    try std.testing.expect(elapsed_ms < 200);

    // 2. Test pipe FD readiness
    var pipe_fds: [2]i32 = undefined;
    const rc = std.os.linux.pipe2(&pipe_fds, .{ .CLOEXEC = true, .NONBLOCK = true });
    try std.testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.errno(rc));
    defer {
        _ = std.os.linux.close(pipe_fds[0]);
        _ = std.os.linux.close(pipe_fds[1]);
    }

    try loop.addFd(pipe_fds[0], 42, .{ .readable = true });
    const msg = "ping";
    _ = std.os.linux.write(pipe_fds[1], msg.ptr, msg.len);

    const n_ready = try loop.poll(&events, 100);
    try std.testing.expectEqual(@as(usize, 1), n_ready);
    try std.testing.expectEqual(@as(u64, 42), events[0].token);
    try std.testing.expectEqual(pipe_fds[0], events[0].fd);
    try std.testing.expect(EventMask.fromU32(events[0].events).readable);

    try loop.removeFd(pipe_fds[0]);
}

test "Loop timer fires inside poll" {
    var loop = try Loop.init(std.testing.allocator);
    defer loop.deinit();

    const State = struct { fired: bool = false };
    var st = State{};
    const cb = struct {
        fn onTimer(_: TimerId, ud: ?*anyopaque) callconv(.c) void {
            const s: *State = @ptrCast(@alignCast(ud.?));
            s.fired = true;
        }
    }.onTimer;

    _ = try loop.addTimer(5 * std.time.ns_per_ms, 0, &cb, &st);
    var events: [4]ReadyEvent = undefined;
    _ = try loop.poll(&events, 200);
    try std.testing.expect(st.fired);
}

test "Loop.addTimer wakes blocked poll thread early" {
    var loop = try Loop.init(std.testing.allocator);
    defer loop.deinit();

    const State = struct {
        loop: *Loop,
        fired: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    };
    var st = State{ .loop = &loop };

    const cb = struct {
        fn onTimer(_: TimerId, ud: ?*anyopaque) callconv(.c) void {
            const s: *State = @ptrCast(@alignCast(ud.?));
            s.fired.store(true, .release);
        }
    }.onTimer;

    const Worker = struct {
        fn run(s: *State) void {
            clock.sleepNs(10 * std.time.ns_per_ms);
            _ = s.loop.addTimer(0, 0, &cb, s) catch return;
        }
    };

    const t0 = clock.nowNs();
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&st});
    var events: [4]ReadyEvent = undefined;
    const n = try loop.poll(&events, 2_000);
    thread.join();
    const elapsed_ms = (clock.nowNs() - t0) / std.time.ns_per_ms;

    try std.testing.expectEqual(@as(usize, 0), n);
    try std.testing.expect(elapsed_ms < 500);

    // If the wake landed just before the timer deadline was observed, one more
    // short poll guarantees the timer fires.
    if (!st.fired.load(.acquire)) {
        _ = try loop.poll(&events, 50);
    }
    try std.testing.expect(st.fired.load(.acquire));
}
