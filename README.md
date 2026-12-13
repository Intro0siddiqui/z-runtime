# z-runtime

Cross-platform Zig (`0.16.0`) OS runtime, event loop, monotonic timer queue, and comptime memory-safety verification layer for **Zawra Browser** — built with zero external C runtime dependencies (no GLib, GObject, or GIO).

## Architecture

`z-runtime` separates **OS-agnostic contracts** from **per-OS backends** via Zig `comptime` dispatch (`switch (builtin.os.tag)`):

- **`src/*.zig` (OS-Agnostic Contracts & Routers):** Shared types, error sets, public APIs, and comptime OS dispatch:
  - `src/safety.zig` — Comptime memory-safety & contract verification engine (enforced by the Zig compiler with zero runtime overhead).
  - `src/types.zig` — Shared POD/FFI types (`FileStat`, `Protection`, `KeyCode`, `DirEntry`, `LogLevel`).
  - `src/fs.zig` — Symlink-safe file I/O (`openReadNoFollow`), arch-independent `statFd`/`statPath`, `createDirAll`, `chmodOwnerOnly`, `atomicCopyFile`, `appendFile`, `unlink`, `rename`, `readDir`.
  - `src/time.zig` & `src/clock.zig` — Monotonic nanosecond timestamps, Unix epoch seconds, and sleep.
  - `src/dynlib.zig` — Portable dynamic library loading (`open`, `openFirst` with auto `.so`/`.dylib`/`.dll`, `lookup`, `lookupProcessGlobal`).
  - `src/dirs.zig` — Standard user/app directories (XDG on Linux, `~/Library` on macOS, `%LOCALAPPDATA%` on Windows) + `absolutize`.
  - `src/env.zig` — Environment variables + RAII `ScopedEnv`.
  - `src/process.zig`, `src/signal.zig`, `src/log.zig` — Process/thread IDs, raw stdio, async-signal-safe / VEH crash handlers, and zero-heap stack-buffered structured logging.
  - `src/mem.zig`, `src/input.zig`, `src/font_cache.zig` — Virtual memory protection (`mprotect`/`VirtualProtect`), OS-neutral `KeyCode` mapping (evdev / Carbon VK / Win32 VK), and font cache prewarm hook.
  - `src/loop.zig`, `src/timer.zig`, `src/c_abi.zig`, `include/z_runtime.h` — Native reactor (`epoll` / `kqueue` / Win32 Event), min-heap timer queue, and stable C ABI (`zr_*`).
- **`src/os/{linux,macos,windows}/*.zig` (Per-OS Backends):** Parallel, self-contained OS implementations verified at compile time against every contract via `safety.verifyBackend(...)`.

## Comptime Memory-Safety Rules (`src/safety.zig`)

1. **Rule 1 — Pointer-Free Value Types (`assertNoPointers`)**: Rejects raw pointers, slices, optional pointers, opaque types, and `std.mem.Allocator` in cross-boundary value types.
2. **Rule 2 — POD & C ABI Layout (`assertPod`, `assertFfiSize`)**: Enforces `extern`/`packed` layout, non-zero size, and exact ABI byte sizes.
3. **Rule 3 — Nominal Owned Handle Typestate (`OwnedHandle`)**: Distinct nominal handle types per OS resource (`fs.Handle` vs `dynlib.Handle`) with `take()` invalidation preventing double-close and handle mixups.
4. **Rule 4 — Bounded Stack Buffers (`BoundedBuf`)**: Fixed-capacity, null-terminated stack buffers for signal-safe logging and syscall path/key formatting.
5. **Rule 5 — Escape-Proof Scratch Scopes (`withScratch`)**: Statically prevents returning pointers/slices or capturing scratch-arena pointers in mutable out-parameters.
6. **Rule 6 — OS Backend Contract & No-C-Pointer-Leak (`verifyBackend`)**: Compiler-checked verification that every OS backend exports all required symbols and never leaks `[*c]T` in public signatures.
7. **Rule 7 — Page Alignment Guards (`assertPageAlignedPtr`)**: Compile-time verification of `>= 4096`-byte alignment for virtual memory protection calls.

## Build & Test

```bash
zig build
zig build test

# Cross-compile verification
zig build -Dtarget=aarch64-linux-gnu
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-windows
```
