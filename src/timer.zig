const std = @import("std");

pub const TimerId = u64;

pub const TimerCallback = *const fn (timer_id: TimerId, userdata: ?*anyopaque) callconv(.c) void;

pub const TimerEntry = struct {
    id: TimerId,
    deadline_ns: u64,
    interval_ns: u64, // 0 = one-shot
    callback: TimerCallback,
    userdata: ?*anyopaque,
    cancelled: bool = false,
};

fn compareTimer(_: void, a: TimerEntry, b: TimerEntry) std.math.Order {
    const ord = std.math.order(a.deadline_ns, b.deadline_ns);
    if (ord != .eq) return ord;
    return std.math.order(a.id, b.id);
}

/// Min-heap timer queue supporting one-shot and repeating timers with O(1)
/// next-deadline queries and thread-safe scheduling/cancellation (including
/// re-entrant calls from inside timer callbacks).
pub const TimerQueue = struct {
    allocator: std.mem.Allocator,
    heap: std.PriorityQueue(TimerEntry, void, compareTimer),
    next_id: TimerId = 1,
    mutex: std.atomic.Mutex = .unlocked,

    pub fn init(allocator: std.mem.Allocator) TimerQueue {
        return .{
            .allocator = allocator,
            .heap = std.PriorityQueue(TimerEntry, void, compareTimer).initContext({}),
        };
    }

    pub fn deinit(self: *TimerQueue) void {
        self.heap.deinit(self.allocator);
    }

    fn lock(self: *TimerQueue) void {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *TimerQueue) void {
        self.mutex.unlock();
    }

    pub const ScheduleResult = struct {
        id: TimerId,
        became_earliest: bool,
    };

    pub fn scheduleWithEarliest(
        self: *TimerQueue,
        now_ns: u64,
        delay_ns: u64,
        interval_ns: u64,
        callback: TimerCallback,
        userdata: ?*anyopaque,
    ) !ScheduleResult {
        self.lock();
        defer self.unlock();

        while (self.heap.peek()) |top| {
            if (top.cancelled) {
                _ = self.heap.pop();
                continue;
            }
            break;
        }
        const prev_earliest: ?u64 = if (self.heap.peek()) |top| top.deadline_ns else null;

        const id = self.next_id;
        self.next_id += 1;
        const deadline = now_ns +| delay_ns;
        try self.heap.push(self.allocator, .{
            .id = id,
            .deadline_ns = deadline,
            .interval_ns = interval_ns,
            .callback = callback,
            .userdata = userdata,
            .cancelled = false,
        });
        const became_earliest = prev_earliest == null or deadline < prev_earliest.?;
        return .{ .id = id, .became_earliest = became_earliest };
    }

    pub fn schedule(
        self: *TimerQueue,
        now_ns: u64,
        delay_ns: u64,
        interval_ns: u64,
        callback: TimerCallback,
        userdata: ?*anyopaque,
    ) !TimerId {
        const res = try self.scheduleWithEarliest(now_ns, delay_ns, interval_ns, callback, userdata);
        return res.id;
    }

    /// Marks the timer with `id` cancelled. Returns true if found and active.
    pub fn cancel(self: *TimerQueue, id: TimerId) bool {
        if (id == 0) return false;
        self.lock();
        defer self.unlock();

        var found = false;
        for (self.heap.items) |*item| {
            if (item.id == id and !item.cancelled) {
                item.cancelled = true;
                found = true;
                break;
            }
        }
        return found;
    }

    /// Discards cancelled entries at the top of the heap and returns the
    /// earliest active deadline, or null if no active timers exist.
    pub fn nextDeadlineNs(self: *TimerQueue) ?u64 {
        self.lock();
        defer self.unlock();

        while (self.heap.peek()) |top| {
            if (top.cancelled) {
                _ = self.heap.pop();
                continue;
            }
            return top.deadline_ns;
        }
        return null;
    }

    /// Computes a clamped poll timeout in milliseconds given `now_ns` and an
    /// optional caller timeout (`max_timeout_ms < 0` means infinite).
    pub fn computeTimeoutMs(self: *TimerQueue, now_ns: u64, max_timeout_ms: i32) i32 {
        const next_ns = self.nextDeadlineNs() orelse return max_timeout_ms;
        if (next_ns <= now_ns) return 0;
        const delta_ns = next_ns - now_ns;
        // Round up to avoid waking up 1ms early and spinning.
        const delta_ms_u64 = (delta_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
        const clamped_ms: i32 = if (delta_ms_u64 > std.math.maxInt(i32))
            std.math.maxInt(i32)
        else
            @intCast(delta_ms_u64);
        if (max_timeout_ms < 0) return clamped_ms;
        return @min(max_timeout_ms, clamped_ms);
    }

    /// Fires all timers whose deadline is `<= now_ns`. Repeating timers are
    /// rescheduled for `now_ns +| interval_ns`. Releases the internal mutex
    /// before invoking each callback so callbacks may re-entrantly call
    /// `schedule`, `cancel`, or `nextDeadlineNs` without deadlocking.
    /// Returns number of callbacks fired.
    pub fn fireDue(self: *TimerQueue, now_ns: u64) usize {
        var fired: usize = 0;
        // Cap fires per tick so a callback that repeatedly schedules 0-delay
        // timers cannot starve the caller in an infinite loop.
        const max_fires_per_tick: usize = 1024;
        while (fired < max_fires_per_tick) {
            self.lock();
            var next_entry: ?TimerEntry = null;
            while (self.heap.peek()) |top| {
                if (top.cancelled) {
                    _ = self.heap.pop();
                    continue;
                }
                if (top.deadline_ns > now_ns) break;
                next_entry = self.heap.pop().?;
                break;
            }
            self.unlock();

            const entry = next_entry orelse break;
            entry.callback(entry.id, entry.userdata);
            fired += 1;
            if (entry.interval_ns > 0) {
                self.lock();
                self.heap.push(self.allocator, .{
                    .id = entry.id,
                    .deadline_ns = now_ns +| entry.interval_ns,
                    .interval_ns = entry.interval_ns,
                    .callback = entry.callback,
                    .userdata = entry.userdata,
                    .cancelled = false,
                }) catch {};
                self.unlock();
            }
        }
        return fired;
    }
};

const TestCounter = struct {
    hits: usize = 0,
    last_id: TimerId = 0,
};

fn testTimerCb(id: TimerId, userdata: ?*anyopaque) callconv(.c) void {
    const ctx: *TestCounter = @ptrCast(@alignCast(userdata.?));
    ctx.hits += 1;
    ctx.last_id = id;
}

test "TimerQueue ordering, cancellation, and repeating" {
    var tq = TimerQueue.init(std.testing.allocator);
    defer tq.deinit();

    var counter = TestCounter{};
    const id1 = try tq.schedule(1000, 500, 0, &testTimerCb, &counter);
    const id2 = try tq.schedule(1000, 100, 0, &testTimerCb, &counter);
    const id3 = try tq.schedule(1000, 200, 200, &testTimerCb, &counter);

    try std.testing.expectEqual(@as(?u64, 1100), tq.nextDeadlineNs());
    try std.testing.expect(tq.cancel(id1));
    try std.testing.expect(!tq.cancel(id1));

    // At t=1150, only id2 fires.
    try std.testing.expectEqual(@as(usize, 1), tq.fireDue(1150));
    try std.testing.expectEqual(@as(usize, 1), counter.hits);
    try std.testing.expectEqual(id2, counter.last_id);

    // At t=1200, repeating id3 fires and reschedules to 1400.
    try std.testing.expectEqual(@as(usize, 1), tq.fireDue(1200));
    try std.testing.expectEqual(@as(usize, 2), counter.hits);
    try std.testing.expectEqual(id3, counter.last_id);
    try std.testing.expectEqual(@as(?u64, 1400), tq.nextDeadlineNs());

    // At t=1600, id1 was cancelled so only id3 fires again.
    try std.testing.expectEqual(@as(usize, 1), tq.fireDue(1600));
    try std.testing.expectEqual(@as(usize, 3), counter.hits);
}

test "TimerQueue cross-thread schedule and cancel concurrency" {
    var tq = TimerQueue.init(std.testing.allocator);
    defer tq.deinit();

    var counter = TestCounter{};
    const WorkerCtx = struct {
        queue: *TimerQueue,
        counter: *TestCounter,
        base_ns: u64,
        cancelled_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    };
    var wctx = WorkerCtx{
        .queue = &tq,
        .counter = &counter,
        .base_ns = 1_000_000,
    };

    const Worker = struct {
        fn run(ctx: *WorkerCtx, worker_idx: usize) void {
            var i: usize = 0;
            while (i < 128) : (i += 1) {
                const delay = @as(u64, @intCast((worker_idx + i) % 10 + 1)) * 100;
                const id = ctx.queue.schedule(ctx.base_ns, delay, 0, &testTimerCb, ctx.counter) catch return;
                if (i % 2 == 0) {
                    if (ctx.queue.cancel(id)) {
                        _ = ctx.cancelled_count.fetchAdd(1, .monotonic);
                    }
                }
                _ = ctx.queue.nextDeadlineNs();
            }
        }
    };

    const num_threads = 4;
    var threads: [num_threads]std.Thread = undefined;
    for (&threads, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, Worker.run, .{ &wctx, idx });
    }
    for (&threads) |*t| {
        t.join();
    }

    const expected_cancelled = num_threads * 64;
    try std.testing.expectEqual(expected_cancelled, wctx.cancelled_count.load(.monotonic));

    const fired = tq.fireDue(wctx.base_ns + 10_000);
    const expected_fired = num_threads * 64;
    try std.testing.expectEqual(expected_fired, fired);
    try std.testing.expectEqual(expected_fired, counter.hits);
    try std.testing.expectEqual(@as(?u64, null), tq.nextDeadlineNs());
}

test "TimerQueue re-entrant schedule and cancel inside callback" {
    var tq = TimerQueue.init(std.testing.allocator);
    defer tq.deinit();

    const ReentrantCtx = struct {
        queue: *TimerQueue,
        victim_id: TimerId = 0,
        child_id: TimerId = 0,
        first_fired: bool = false,
        victim_fired: bool = false,
        child_fired: bool = false,
        cancelled_victim: bool = false,
    };

    const childCb = struct {
        fn onTimer(_: TimerId, ud: ?*anyopaque) callconv(.c) void {
            const ctx: *ReentrantCtx = @ptrCast(@alignCast(ud.?));
            ctx.child_fired = true;
        }
    }.onTimer;

    const victimCb = struct {
        fn onTimer(_: TimerId, ud: ?*anyopaque) callconv(.c) void {
            const ctx: *ReentrantCtx = @ptrCast(@alignCast(ud.?));
            ctx.victim_fired = true;
        }
    }.onTimer;

    const firstCb = struct {
        fn onTimer(_: TimerId, ud: ?*anyopaque) callconv(.c) void {
            const ctx: *ReentrantCtx = @ptrCast(@alignCast(ud.?));
            ctx.first_fired = true;
            // Re-entrantly cancel another timer due in the same tick.
            ctx.cancelled_victim = ctx.queue.cancel(ctx.victim_id);
            // Re-entrantly schedule a new future timer.
            ctx.child_id = ctx.queue.schedule(1000, 500, 0, &childCb, ctx) catch 0;
        }
    }.onTimer;

    var ctx = ReentrantCtx{ .queue = &tq };
    _ = try tq.schedule(1000, 100, 0, &firstCb, &ctx);
    ctx.victim_id = try tq.schedule(1000, 100, 0, &victimCb, &ctx);

    // At t=1200, first fires, cancels victim (so victim does NOT fire), and adds child at t=1500.
    try std.testing.expectEqual(@as(usize, 1), tq.fireDue(1200));
    try std.testing.expect(ctx.first_fired);
    try std.testing.expect(ctx.cancelled_victim);
    try std.testing.expect(!ctx.victim_fired);
    try std.testing.expect(ctx.child_id != 0);
    try std.testing.expect(!ctx.child_fired);
    try std.testing.expectEqual(@as(?u64, 1500), tq.nextDeadlineNs());

    // At t=1500, child fires.
    try std.testing.expectEqual(@as(usize, 1), tq.fireDue(1500));
    try std.testing.expect(ctx.child_fired);
    try std.testing.expectEqual(@as(?u64, null), tq.nextDeadlineNs());
}
