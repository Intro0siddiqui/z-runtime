#pragma once

#ifndef Z_RUNTIME_H
#define Z_RUNTIME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32) || defined(__CYGWIN__)
#  if defined(ZRT_SHARED_BUILD)
#    define ZRT_API __declspec(dllexport)
#  elif defined(ZRT_SHARED_IMPORT)
#    define ZRT_API __declspec(dllimport)
#  else
#    define ZRT_API
#  endif
#elif defined(__GNUC__) || defined(__clang__)
#  define ZRT_API __attribute__((visibility("default")))
#else
#  define ZRT_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * ABI Version, Status Codes, Protection Flags, and Core Types
 * ============================================================================ */

#define ZRT_ABI_VERSION 1u

typedef enum ZrtStatus {
    ZRT_OK                   = 0,
    ZRT_ERR_INVALID_ARG      = -1,
    ZRT_ERR_BUFFER_TOO_SMALL = -2,
    ZRT_ERR_NOT_FOUND        = -3,
    ZRT_ERR_ACCESS_DENIED    = -4,
    ZRT_ERR_ALREADY_EXISTS   = -5,
    ZRT_ERR_IS_SYMLINK       = -6,
    ZRT_ERR_BAD_HANDLE       = -7,
    ZRT_ERR_OUT_OF_MEMORY    = -8,
    ZRT_ERR_UNSUPPORTED      = -9,
    ZRT_ERR_IO               = -10
} ZrtStatus;

typedef enum ZrtProtFlags {
    ZRT_PROT_NONE  = 0u,
    ZRT_PROT_READ  = 1u << 0,
    ZRT_PROT_WRITE = 1u << 1,
    ZRT_PROT_EXEC  = 1u << 2
} ZrtProtFlags;

typedef enum ZrtLogLevel {
    ZRT_LOG_DEBUG = 0u,
    ZRT_LOG_INFO  = 1u,
    ZRT_LOG_WARN  = 2u,
    ZRT_LOG_ERROR = 3u
} ZrtLogLevel;

typedef struct ZrtFile ZrtFile;
typedef struct ZrtDynLib ZrtDynLib;

typedef struct ZrtFileStat {
    uint64_t size;
    uint8_t  is_regular;
    uint8_t  is_dir;
    uint8_t  is_symlink;
    uint8_t  _reserved[5];
} ZrtFileStat;

typedef enum ZrtExitKind {
    ZRT_EXIT_EXITED   = 0u,
    ZRT_EXIT_SIGNALED = 1u,
    ZRT_EXIT_UNKNOWN  = 2u
} ZrtExitKind;

typedef enum ZrtPipePollState {
    ZRT_PIPE_PENDING = 0u,
    ZRT_PIPE_READY   = 1u,
    ZRT_PIPE_EOF     = 2u
} ZrtPipePollState;

typedef struct ZrtExitStatus {
    uint8_t kind;
    uint8_t _pad[3];
    int32_t code;
} ZrtExitStatus;

/* Returns the z-runtime C-ABI version (currently 1). */
ZRT_API uint32_t zrt_abi_version(void);

/* ============================================================================
 * Time
 * ============================================================================ */

/* Monotonic timestamp in nanoseconds (never jumps backward). */
ZRT_API uint64_t zrt_time_monotonic_ns(void);

/* Wall-clock Unix epoch timestamp in seconds. */
ZRT_API uint64_t zrt_time_realtime_secs(void);

/* Sleeps the current thread for `ns` nanoseconds (best-effort). */
ZRT_API void zrt_time_sleep_ns(uint64_t ns);

/* ============================================================================
 * Process & Raw Stdio
 * ============================================================================ */

/* Current process ID. */
ZRT_API uint32_t zrt_process_pid(void);

/* Current thread ID. */
ZRT_API uint64_t zrt_process_tid(void);

/*
 * Writes a stable per-user identifier (numeric UID on POSIX, username on Windows)
 * into `out_buf` (NUL-terminated when `out_cap > len`). Always sets `*out_len`
 * (when non-NULL) to the exact UTF-8 byte length excluding NUL.
 */
ZRT_API int32_t zrt_process_uid_or_user_tag(char *out_buf, size_t out_cap, size_t *out_len);

/* Writes all bytes directly to stdout without buffering. */
ZRT_API int32_t zrt_process_write_stdout(const uint8_t *ptr, size_t len);

/* Writes all bytes directly to stderr without buffering. */
ZRT_API int32_t zrt_process_write_stderr(const uint8_t *ptr, size_t len);

/*
 * Polls a raw OS pipe handle for readability up to `timeout_ms` and reads
 * available bytes into `out_buf`. Writes a ZrtPipePollState value to `*out_state`
 * and bytes read to `*out_read`.
 */
ZRT_API int32_t zrt_process_poll_read_pipe(int64_t raw_handle,
                                           uint8_t *out_buf, size_t out_cap,
                                           int32_t timeout_ms,
                                           uint8_t *out_state, size_t *out_read);

/*
 * Polls a supervisor exit-status pipe for a 4-byte exit word. Sets `*out_ready`
 * to true and populates `*out_status` when an exit status arrives, or sets
 * `*out_ready` to false when pending.
 */
ZRT_API int32_t zrt_process_poll_exit_pipe(int64_t raw_handle, int32_t timeout_ms,
                                           bool *out_ready, ZrtExitStatus *out_status);

/* Decodes a raw POSIX waitpid(2) status word into `ZrtExitStatus`. */
ZRT_API int32_t zrt_process_decode_wait_status(int32_t raw_status, ZrtExitStatus *out_status);

/* ============================================================================
 * Environment Variables
 * ============================================================================ */

/* Gets environment variable `key`. Returns ZRT_ERR_NOT_FOUND if unset. */
ZRT_API int32_t zrt_env_get(const char *key_ptr, size_t key_len,
                            char *out_buf, size_t out_cap, size_t *out_len);

/* Gets environment variable `key` only if set and non-empty. */
ZRT_API int32_t zrt_env_get_non_empty(const char *key_ptr, size_t key_len,
                                      char *out_buf, size_t out_cap, size_t *out_len);

/* Returns true if `key` is set to "1", "true", "yes", or "on" (case-insensitive). */
ZRT_API bool zrt_env_is_truthy(const char *key_ptr, size_t key_len);

/* Sets environment variable `key` to `val` for the current process. */
ZRT_API int32_t zrt_env_set(const char *key_ptr, size_t key_len,
                            const char *val_ptr, size_t val_len);

/* Unsets environment variable `key` from the current process. */
ZRT_API int32_t zrt_env_unset(const char *key_ptr, size_t key_len);

/* ============================================================================
 * Standard Directories
 * ============================================================================ */

/* Resolves the user profile/config directory for `app`. */
ZRT_API int32_t zrt_dirs_profile(const char *app_ptr, size_t app_len,
                                 char *out_buf, size_t out_cap, size_t *out_len);

/* Resolves the cache directory for `app`. */
ZRT_API int32_t zrt_dirs_cache(const char *app_ptr, size_t app_len,
                               char *out_buf, size_t out_cap, size_t *out_len);

/* Resolves the persistent application data directory for `app`. */
ZRT_API int32_t zrt_dirs_data(const char *app_ptr, size_t app_len,
                              char *out_buf, size_t out_cap, size_t *out_len);

/* Resolves the user's Downloads directory. */
ZRT_API int32_t zrt_dirs_downloads(char *out_buf, size_t out_cap, size_t *out_len);

/* Resolves the system temporary directory. */
ZRT_API int32_t zrt_dirs_temp(char *out_buf, size_t out_cap, size_t *out_len);

/* Resolves the current working directory. */
ZRT_API int32_t zrt_dirs_current(char *out_buf, size_t out_cap, size_t *out_len);

/* ============================================================================
 * Dynamic Library Loading
 * ============================================================================ */

/* Returns the platform shared library suffix (".so", ".dylib", or ".dll"). */
ZRT_API int32_t zrt_dynlib_shared_ext(char *out_buf, size_t out_cap, size_t *out_len);

/* Opens a shared library by path or platform search name. */
ZRT_API int32_t zrt_dynlib_open(const char *path_ptr, size_t path_len, ZrtDynLib **out_lib);

/* Closes a dynamic library handle (NULL-safe). */
ZRT_API void zrt_dynlib_close(ZrtDynLib *lib);

/* Looks up a symbol address in `lib`, or NULL if not found. */
ZRT_API void *zrt_dynlib_lookup(ZrtDynLib *lib, const char *sym_ptr, size_t sym_len);

/* Looks up a symbol across already-loaded process modules, or NULL if not found. */
ZRT_API void *zrt_dynlib_lookup_global(const char *sym_ptr, size_t sym_len);

/* ============================================================================
 * Virtual Memory
 * ============================================================================ */

/* OS virtual memory page size in bytes (>= 4096). */
ZRT_API size_t zrt_mem_page_size(void);

/*
 * Updates memory protection covering `[ptr, ptr + len)`.
 * If `len == 0`, returns `ZRT_OK` as a no-op (after validating `prot_flags`).
 * If `ptr` is not page-aligned, it is rounded down to the page boundary and
 * `len` is expanded to cover `[aligned_start, ptr + len)`.
 * `prot_flags` must be a bitmask of `ZrtProtFlags`.
 */
ZRT_API int32_t zrt_mem_protect(void *ptr, size_t len, uint32_t prot_flags);

/* ============================================================================
 * Filesystem
 * ============================================================================ */

/* Opens an existing file read-only without following a final symlink. */
ZRT_API int32_t zrt_fs_open_read_nofollow(const char *path_ptr, size_t path_len, ZrtFile **out_file);

/* Opens or creates a file for writing (truncating existing content). */
ZRT_API int32_t zrt_fs_open_write_create(const char *path_ptr, size_t path_len,
                                         uint32_t mode, ZrtFile **out_file);

/* Closes a file handle (NULL-safe). */
ZRT_API void zrt_fs_close(ZrtFile *file);

/* Reads up to `buf_len` bytes from `file`. Writes bytes read (0 on EOF) to `*out_read`. */
ZRT_API int32_t zrt_fs_read(ZrtFile *file, uint8_t *out_buf, size_t buf_len, size_t *out_read);

/* Seeks `file` to absolute byte `offset` (>= 0). Writes new position to `*out_pos` (if non-NULL). */
ZRT_API int32_t zrt_fs_seek(ZrtFile *file, int64_t offset, uint64_t *out_pos);

/* Writes all `data_len` bytes to `file`. */
ZRT_API int32_t zrt_fs_write_all(ZrtFile *file, const uint8_t *data_ptr, size_t data_len);

/* Populates `out_stat` for an open file handle. */
ZRT_API int32_t zrt_fs_stat_fd(ZrtFile *file, ZrtFileStat *out_stat);

/* Populates `out_stat` for a path (does not follow final symlink). */
ZRT_API int32_t zrt_fs_stat_path(const char *path_ptr, size_t path_len, ZrtFileStat *out_stat);

/* Recursively creates `path` and any missing parent directories. */
ZRT_API int32_t zrt_fs_create_dir_all(const char *path_ptr, size_t path_len);

/* Restricts permissions on `path` to owner-only (0700 dirs, 0600 files on POSIX). */
ZRT_API int32_t zrt_fs_chmod_owner_only(const char *path_ptr, size_t path_len, bool is_dir);

/* Atomically copies `src` to `dst` via sibling temp file + rename/replace. */
ZRT_API int32_t zrt_fs_atomic_copy_file(const char *src_ptr, size_t src_len,
                                        const char *dst_ptr, size_t dst_len);

/* Appends `data_len` bytes to `path`, creating it if needed. */
ZRT_API int32_t zrt_fs_append_file(const char *path_ptr, size_t path_len,
                                   const uint8_t *data_ptr, size_t data_len);

/* Removes a file or symlink at `path`. */
ZRT_API int32_t zrt_fs_unlink(const char *path_ptr, size_t path_len);

/* Renames/replaces `old_path` to `new_path`. */
ZRT_API int32_t zrt_fs_rename(const char *old_ptr, size_t old_len,
                              const char *new_ptr, size_t new_len);

/*
 * Callback invoked for each non-dot directory entry by `zrt_fs_list_dir`.
 * `name_ptr`/`name_len` is valid only for the duration of the callback and is
 * not guaranteed to be NUL-terminated. Return 0 to continue iteration, or any
 * non-zero value to stop early (in which case `zrt_fs_list_dir` returns ZRT_OK).
 */
typedef int32_t (*ZrtFsDirEntryCallback)(
    void *ctx,
    const char *name_ptr,
    size_t name_len,
    uint8_t is_dir,
    uint8_t is_symlink
);

/*
 * Lists non-dot entries in directory `path` without heap allocation.
 * Skips `.` and `..`. Stops early and returns ZRT_OK if `cb` returns non-zero.
 * Returns ZRT_ERR_INVALID_ARG on NULL/empty path, NULL `cb`, or non-directory,
 * ZRT_ERR_NOT_FOUND if `path` does not exist, ZRT_ERR_ACCESS_DENIED on EACCES/EPERM.
 */
ZRT_API int32_t zrt_fs_list_dir(
    const char *path_ptr,
    size_t path_len,
    ZrtFsDirEntryCallback cb,
    void *ctx
);

/* ============================================================================
 * Signal / Crash Handler
 * ============================================================================ */

/* Installs an async-signal-safe (POSIX) or vectored exception (Windows) crash handler. */
ZRT_API int32_t zrt_signal_install_crash_handler(const char *path_ptr, size_t path_len);

/* Returns true if the crash handler has been installed in this process. */
ZRT_API bool zrt_signal_is_crash_handler_installed(void);

/* ============================================================================
 * Input
 * ============================================================================ */

/* Maps a native platform scancode/VK into an OS-neutral KeyCode (u16). */
ZRT_API uint16_t zrt_input_from_native_scancode(uint32_t code);

/* ============================================================================
 * Font Cache
 * ============================================================================ */

/* Prewarms the platform font cache if required. */
ZRT_API void zrt_font_cache_prewarm(void);

/* ============================================================================
 * Structured Logging
 * ============================================================================ */

/* Emits a structured log line to stderr (level: 0=DEBUG, 1=INFO, 2=WARN, 3=ERROR). */
ZRT_API void zrt_log_write(uint32_t level,
                           const char *tag_ptr, size_t tag_len,
                           const char *msg_ptr, size_t msg_len);

/* ============================================================================
 * Native File Picker Dialog & File URI Decoding
 * ============================================================================ */

/*
 * Pure-Zig RFC 8089 `file://` URI decoder (`file:///...` and `file://localhost/...`).
 * Rejects invalid percent escapes and embedded NUL (`%00`) bytes with ZRT_ERR_INVALID_ARG.
 */
ZRT_API int32_t zrt_dialog_decode_file_uri(const char *uri_ptr, size_t uri_len,
                                           char *out_buf, size_t out_cap, size_t *out_len);

/*
 * Opens the platform native file/directory picker dialog (single-shot semantics).
 * `out_buf` MUST be non-NULL and `out_cap` MUST be > 0; passing NULL or 0
 * immediately returns ZRT_ERR_INVALID_ARG without opening the modal UI.
 * Callers should provide a sufficiently large buffer (e.g. 4096+ bytes) in a
 * single call rather than probing with NULL, as each call opens the native dialog.
 * Writes NUL-separated UTF-8 paths with a trailing NUL into `out_buf` and the
 * total byte length excluding the final NUL into `*out_len`.
 * Sets `*out_cancelled` (if non-NULL) to true when the user cancels.
 */
ZRT_API int32_t zrt_dialog_open_file(const char *title_ptr, size_t title_len,
                                     bool multiple, bool directory,
                                     char *out_buf, size_t out_cap,
                                     size_t *out_len, bool *out_cancelled);

/* ============================================================================
 * Legacy Event Loop & Clock Exports (`zr_*`, preserved for backwards compat)
 * ============================================================================ */

typedef struct ZrLoop ZrLoop;

typedef enum ZrEventFlags {
    ZR_EVENT_READABLE = 1 << 0,
    ZR_EVENT_WRITABLE = 1 << 1,
    ZR_EVENT_ERROR    = 1 << 2,
    ZR_EVENT_HANGUP   = 1 << 3
} ZrEventFlags;

typedef struct ZrReadyEvent {
    uint64_t token;
    int32_t  fd;
    uint32_t events;
} ZrReadyEvent;

typedef void (*ZrTimerCallback)(uint64_t timer_id, void *userdata);

/* Monotonic clock in nanoseconds. */
ZRT_API uint64_t zr_clock_now_ns(void);

/* Create and destroy a cross-platform event loop. */
ZRT_API ZrLoop *zr_loop_create(void);
ZRT_API void    zr_loop_destroy(ZrLoop *loop);

/* Wake a blocked zr_loop_poll() from another thread (signal/thread-safe). */
ZRT_API bool    zr_loop_wake(ZrLoop *loop);

/* Register, update, or remove a file descriptor (Linux/macOS/BSD). */
ZRT_API bool    zr_loop_add_fd(ZrLoop *loop, int32_t fd, uint64_t token, uint32_t interest_mask);
ZRT_API bool    zr_loop_mod_fd(ZrLoop *loop, int32_t fd, uint64_t token, uint32_t interest_mask);
ZRT_API bool    zr_loop_remove_fd(ZrLoop *loop, int32_t fd);

/* Schedule one-shot (interval_ns == 0) or repeating timers. Returns 0 on failure. */
ZRT_API uint64_t zr_loop_add_timer(ZrLoop *loop, uint64_t delay_ns, uint64_t interval_ns,
                                   ZrTimerCallback cb, void *userdata);
ZRT_API bool     zr_loop_cancel_timer(ZrLoop *loop, uint64_t timer_id);

/*
 * Block until at least one FD is ready, a timer fires, wake() is called,
 * or max_timeout_ms elapses (negative = wait indefinitely, 0 = non-blocking).
 * Fires due timers before returning. Returns number of ready FD events written
 * to out_events, or -1 on error.
 */
ZRT_API int32_t zr_loop_poll(ZrLoop *loop, ZrReadyEvent *out_events, size_t max_events,
                             int32_t max_timeout_ms);

#ifdef __cplusplus
}
#endif

#endif /* Z_RUNTIME_H */
