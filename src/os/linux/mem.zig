//! Linux virtual memory page protection backend (`mprotect`).

const std = @import("std");
const linux = std.os.linux;
const types = @import("../../types.zig");

pub const Error = error{
    AccessDenied,
    OutOfMemory,
    InvalidArgument,
    Unexpected,
};

/// Returns the OS virtual memory page size in bytes.
pub fn pageSize() usize {
    return std.heap.page_size_min;
}

/// Updates memory page protection on `[ptr, ptr + len)` via `mprotect`.
pub fn protect(ptr: [*]align(4096) u8, len: usize, prot: types.Protection) Error!void {
    const linux_prot: linux.PROT = .{
        .READ = prot.read,
        .WRITE = prot.write,
        .EXEC = prot.exec,
    };
    const rc = linux.mprotect(ptr, len, linux_prot);
    switch (linux.errno(rc)) {
        .SUCCESS => return,
        .ACCES => return error.AccessDenied,
        .NOMEM => return error.OutOfMemory,
        .INVAL => return error.InvalidArgument,
        else => return error.Unexpected,
    }
}
