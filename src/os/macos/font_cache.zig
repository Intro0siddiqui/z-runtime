//! macOS/Darwin font cache prewarm hook (no-op; CoreText manages font caching natively).

/// Prewarms the platform font cache (no-op on macOS CoreText).
pub fn prewarm() void {}
