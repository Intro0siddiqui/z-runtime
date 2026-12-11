const std = @import("std");
const linux_epoll = @import("linux_epoll.zig");

pub const EventMask = linux_epoll.EventMask;
pub const ReadyEvent = linux_epoll.ReadyEvent;

const windows = std.os.windows;
const INFINITE: u32 = 0xFFFF_FFFF;

extern "kernel32" fn CreateEventW(
    lpEventAttributes: ?*anyopaque,
    bManualReset: c_int,
    bInitialState: c_int,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?windows.HANDLE;

extern "kernel32" fn SetEvent(hEvent: windows.HANDLE) callconv(.winapi) c_int;
extern "kernel32" fn WaitForSingleObject(hHandle: windows.HANDLE, dwMilliseconds: u32) callconv(.winapi) u32;

/// Windows Event-based wakeup & timer reactor backend.
/// (Socket/HANDLE multiplexing can be extended to IOCP when Windows UI lands.)
pub const Backend = struct {
    wake_event: windows.HANDLE,

    pub fn init(_: std.mem.Allocator) !Backend {
        const handle = CreateEventW(null, 0, 0, null) orelse {
            return error.CreateEventFailed;
        };
        return .{ .wake_event = handle };
    }

    pub fn deinit(self: *Backend) void {
        windows.CloseHandle(self.wake_event);
    }

    pub fn wake(self: *const Backend) bool {
        return SetEvent(self.wake_event) != 0;
    }

    pub fn addFd(_: *Backend, _: i32, _: u64, _: EventMask) !void {
        return error.UnsupportedOnWindows;
    }

    pub fn modFd(_: *Backend, _: i32, _: u64, _: EventMask) !void {
        return error.UnsupportedOnWindows;
    }

    pub fn removeFd(_: *Backend, _: i32) !void {
        return error.UnsupportedOnWindows;
    }

    pub fn wait(self: *Backend, _: []ReadyEvent, timeout_ms: i32) !usize {
        const ms: u32 = if (timeout_ms < 0) INFINITE else @intCast(timeout_ms);
        _ = WaitForSingleObject(self.wake_event, ms);
        return 0;
    }
};
