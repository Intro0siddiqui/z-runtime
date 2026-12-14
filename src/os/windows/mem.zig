//! Windows virtual memory protection backend using VirtualProtect.

const types = @import("../../types.zig");

pub const Error = error{
    InvalidLength,
    AccessDenied,
    OutOfMemory,
    InvalidArgument,
    Unexpected,
};

const PAGE_NOACCESS: u32 = 0x01;
const PAGE_READONLY: u32 = 0x02;
const PAGE_READWRITE: u32 = 0x04;
const PAGE_EXECUTE: u32 = 0x10;
const PAGE_EXECUTE_READ: u32 = 0x20;
const PAGE_EXECUTE_READWRITE: u32 = 0x40;

const ERROR_ACCESS_DENIED: u32 = 5;
const ERROR_NOT_ENOUGH_MEMORY: u32 = 8;
const ERROR_OUTOFMEMORY: u32 = 14;
const ERROR_INVALID_PARAMETER: u32 = 87;
const ERROR_INVALID_ADDRESS: u32 = 487;

extern "kernel32" fn VirtualProtect(
    lpAddress: *anyopaque,
    dwSize: usize,
    flNewProtect: u32,
    lpflOldProtect: *u32,
) callconv(.winapi) c_int;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

/// Returns the standard Windows page size (4096 bytes).
pub fn pageSize() usize {
    return 4096;
}

/// Updates virtual memory page protection on `[ptr, ptr + len)` via `VirtualProtect`.
pub fn protect(ptr: [*]align(4096) u8, len: usize, prot: types.Protection) Error!void {
    if (len == 0) return error.InvalidLength;

    const fl_new_protect: u32 = if (prot.exec)
        (if (prot.write) PAGE_EXECUTE_READWRITE else if (prot.read) PAGE_EXECUTE_READ else PAGE_EXECUTE)
    else if (prot.write)
        PAGE_READWRITE
    else if (prot.read)
        PAGE_READONLY
    else
        PAGE_NOACCESS;

    var old_protect: u32 = 0;
    if (VirtualProtect(@ptrCast(ptr), len, fl_new_protect, &old_protect) == 0) {
        return switch (GetLastError()) {
            ERROR_ACCESS_DENIED => error.AccessDenied,
            ERROR_NOT_ENOUGH_MEMORY, ERROR_OUTOFMEMORY => error.OutOfMemory,
            ERROR_INVALID_PARAMETER, ERROR_INVALID_ADDRESS => error.InvalidArgument,
            else => error.Unexpected,
        };
    }
}
