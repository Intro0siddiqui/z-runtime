const std = @import("std");
const clock = @import("clock.zig");
const loop_mod = @import("loop.zig");

pub const ZrLoop = opaque {};
pub const ZrReadyEvent = loop_mod.ReadyEvent;
pub const ZrTimerCallback = loop_mod.TimerCallback;

fn asLoop(ptr: ?*ZrLoop) ?*loop_mod.Loop {
    const p = ptr orelse return null;
    return @ptrCast(@alignCast(p));
}

pub export fn zr_clock_now_ns() callconv(.c) u64 {
    return clock.nowNs();
}

pub export fn zr_loop_create() callconv(.c) ?*ZrLoop {
    const allocator = std.heap.page_allocator;
    const obj = allocator.create(loop_mod.Loop) catch return null;
    obj.* = loop_mod.Loop.init(allocator) catch {
        allocator.destroy(obj);
        return null;
    };
    return @ptrCast(obj);
}

pub export fn zr_loop_destroy(loop: ?*ZrLoop) callconv(.c) void {
    const l = asLoop(loop) orelse return;
    const allocator = l.allocator;
    l.deinit();
    allocator.destroy(l);
}

pub export fn zr_loop_wake(loop: ?*ZrLoop) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    return l.wake();
}

pub export fn zr_loop_add_fd(loop: ?*ZrLoop, fd: i32, token: u64, interest_mask: u32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    l.addFd(fd, token, loop_mod.EventMask.fromU32(interest_mask)) catch return false;
    return true;
}

pub export fn zr_loop_mod_fd(loop: ?*ZrLoop, fd: i32, token: u64, interest_mask: u32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    l.modFd(fd, token, loop_mod.EventMask.fromU32(interest_mask)) catch return false;
    return true;
}

pub export fn zr_loop_remove_fd(loop: ?*ZrLoop, fd: i32) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    l.removeFd(fd) catch return false;
    return true;
}

pub export fn zr_loop_add_timer(
    loop: ?*ZrLoop,
    delay_ns: u64,
    interval_ns: u64,
    cb: ?ZrTimerCallback,
    userdata: ?*anyopaque,
) callconv(.c) u64 {
    const l = asLoop(loop) orelse return 0;
    const callback = cb orelse return 0;
    return l.addTimer(delay_ns, interval_ns, callback, userdata) catch 0;
}

pub export fn zr_loop_cancel_timer(loop: ?*ZrLoop, timer_id: u64) callconv(.c) bool {
    const l = asLoop(loop) orelse return false;
    return l.cancelTimer(timer_id);
}

pub export fn zr_loop_poll(
    loop: ?*ZrLoop,
    out_events: ?[*]ZrReadyEvent,
    max_events: usize,
    max_timeout_ms: i32,
) callconv(.c) i32 {
    const l = asLoop(loop) orelse return -1;
    const slice: []ZrReadyEvent = if (out_events) |ptr| ptr[0..max_events] else &.{};
    const n = l.poll(slice, max_timeout_ms) catch return -1;
    return @intCast(n);
}

test "C ABI lifecycle and timer" {
    const l = zr_loop_create() orelse return error.CreateFailed;
    defer zr_loop_destroy(l);

    try std.testing.expect(zr_clock_now_ns() > 0);
    try std.testing.expect(zr_loop_wake(l));

    var ev: [4]ZrReadyEvent = undefined;
    const n = zr_loop_poll(l, &ev, ev.len, 10);
    try std.testing.expectEqual(@as(i32, 0), n);
}
