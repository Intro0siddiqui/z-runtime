# z-runtime

Cross-platform Zig (`0.16.0`) event loop, monotonic timer queue, and OS runtime for **Zawra Browser** — built with zero external C runtime dependencies (no GLib, GObject, or GIO).

## Scope
- **Monotonic Clock (`src/clock.zig`)**: Nanosecond monotonic timestamps across Linux (`clock_gettime`), macOS/BSD (`clock_gettime`), and Windows (`QueryPerformanceCounter`).
- **Timer Queue (`src/timer.zig`)**: Min-heap one-shot and repeating timers with O(1) next-deadline lookup and safe cancellation.
- **Cross-Platform Reactor (`src/loop.zig`)**:
  - **Linux**: `epoll_create1` / `epoll_ctl` / `epoll_wait` + `eventfd` cross-thread wakeup (0% idle CPU, no 1 ms polling).
  - **macOS / BSD**: `kqueue` / `kevent` + `EVFILT_USER` cross-thread wakeup.
  - **Windows**: `CreateEventW` / `WaitForSingleObject` wakeup & timer pacing backend.
- **C ABI (`include/z_runtime.h`, `src/c_abi.zig`)**: Stable `zr_*` FFI surface for Rust and C++ callers (e.g. a future GLib-free WebKit `WTF::RunLoop`).

## Build & Test
```bash
zig build
zig build test
```
