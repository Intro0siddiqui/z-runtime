//! z-runtime C-ABI library root (`libz_runtime.a` / `libz_runtime.so` / `z_runtime_shared.dll`).
//!
//! Kept separate from `src/root.zig` so Zig consumers importing the `"z-runtime"`
//! module do not transitively emit `zrt_*` / `zr_*` C-ABI symbols and collide
//! with `libz_runtime.a` at link time.

pub const root = @import("root.zig");
pub const c_abi = root.c_abi;

comptime {
    _ = root;
    _ = c_abi;
    root.safety.verifyModule("c_abi", c_abi);
}

test {
    _ = root;
    _ = c_abi;
}
