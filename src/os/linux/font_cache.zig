//! Linux Fontconfig cache prewarm backend.

const dynlib = @import("../../dynlib.zig");

const FcInitLoadConfigAndFontsFn = *const fn () callconv(.c) ?*anyopaque;

/// Best-effort prewarm of the Fontconfig font cache via `libfontconfig.so.1`.
/// Silently no-ops if Fontconfig is not installed on the system.
pub fn prewarm() void {
    var lib = dynlib.Library.open("libfontconfig.so.1") catch return;
    defer lib.close();

    if (lib.lookup(FcInitLoadConfigAndFontsFn, "FcInitLoadConfigAndFonts")) |init_fn| {
        _ = init_fn();
    }
}
