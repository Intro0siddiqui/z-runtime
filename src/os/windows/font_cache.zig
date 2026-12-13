//! Windows font cache backend (no-op; DirectWrite manages font caching natively).

/// No-op on Windows since DirectWrite manages system font caching natively.
pub fn prewarm() void {}
