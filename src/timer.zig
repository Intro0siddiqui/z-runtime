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
/// next-deadline queries and safe cancellation (including from inside callbacks).
pub const TimerQueue = struct {
    allocator: std.mem.Allocator,
    heap: std.PriorityQueue(TimerEntry, void, compareTimer),
    next_id: TimerId = 1,

    pub fn init(allocator: std.mem.Allocator) TimerQueue {
        return .{
            .allocator = allocator,
            .heap = std.PriorityQueue(TimerEntry, void, compareTimer).initContext({}),
        };
    }

    pub fn deinit(self: *TimerQueue) void {
        self.heap.deinit(self.allocator);
    }

    pub fn schedule(
        self: *TimerQueue,
        now_ns: u64,
        delay_ns: u64,
        interval_ns: u64,
        callback: TimerCallback,
        userdata: ?*anyopaque,
    ) !TimerId {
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
        return id;
    }

    /// Marks the timer with `id` cancelled. Returns true if found and active.
    pub fn cancel(self: *TimerQueue, id: TimerId) bool {
        if (id == 0) return false;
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
    /// rescheduled for `now_ns +| interval_ns`. Returns number of callbacks fired.
    pub fn fireDue(self: *TimerQueue, now_ns: u64) usize {
        var fired: usize = 0;
        // Cap reschedules per tick by collecting due entries first so a 0-interval
        // or slow callback cannot starve the caller in an infinite loop.
        var due_buf: [64]TimerEntry = undefined;
        while (true) {
            var batch_len: usize = 0;
            while (batch_len < due_buf.len) {
                const top = self.heap.peek() orelse break;
                if (top.cancelled) {
                    _ = self.heap.pop();
                    continue;
                }
                if (top.deadline_ns > now_ns) break;
                due_buf[batch_len] = self.heap.pop().?;
                batch_len += 1;
            }
            if (batch_len == 0) break;

            for (due_buf[0..batch_len]) |entry| {
                entry.callback(entry.id, entry.userdata);
                fired += 1;
                if (entry.interval_ns > 0) {
                    self.heap.push(self.allocator, .{
                        .id = entry.id,
                        .deadline_ns = now_ns +| entry.interval_ns,
                        .interval_ns = entry.interval_ns,
                        .callback = entry.callback,
                        .userdata = entry.userdata,
                        .cancelled = false,
                    }) catch {};
                }
            }
            if (batch_len < due_buf.len) break;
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
