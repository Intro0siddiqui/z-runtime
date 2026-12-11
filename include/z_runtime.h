#ifndef Z_RUNTIME_H
#define Z_RUNTIME_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ZrLoop ZrLoop;

typedef enum ZrEventFlags {
    ZR_EVENT_READABLE = 1 << 0,
    ZR_EVENT_WRITABLE = 1 << 1,
    ZR_EVENT_ERROR    = 1 << 2,
    ZR_EVENT_HANGUP   = 1 << 3,
} ZrEventFlags;

typedef struct ZrReadyEvent {
    uint64_t token;
    int32_t  fd;
    uint32_t events;
} ZrReadyEvent;

typedef void (*ZrTimerCallback)(uint64_t timer_id, void *userdata);

/* Monotonic clock in nanoseconds. */
uint64_t zr_clock_now_ns(void);

/* Create and destroy a cross-platform event loop. */
ZrLoop *zr_loop_create(void);
void    zr_loop_destroy(ZrLoop *loop);

/* Wake a blocked zr_loop_poll() from another thread (signal/thread-safe). */
bool    zr_loop_wake(ZrLoop *loop);

/* Register, update, or remove a file descriptor (Linux/macOS/BSD). */
bool    zr_loop_add_fd(ZrLoop *loop, int32_t fd, uint64_t token, uint32_t interest_mask);
bool    zr_loop_mod_fd(ZrLoop *loop, int32_t fd, uint64_t token, uint32_t interest_mask);
bool    zr_loop_remove_fd(ZrLoop *loop, int32_t fd);

/* Schedule one-shot (interval_ns == 0) or repeating timers. Returns 0 on failure. */
uint64_t zr_loop_add_timer(ZrLoop *loop, uint64_t delay_ns, uint64_t interval_ns,
                           ZrTimerCallback cb, void *userdata);
bool     zr_loop_cancel_timer(ZrLoop *loop, uint64_t timer_id);

/*
 * Block until at least one FD is ready, a timer fires, wake() is called,
 * or max_timeout_ms elapses (negative = wait indefinitely, 0 = non-blocking).
 * Fires due timers before returning. Returns number of ready FD events written
 * to out_events, or -1 on error.
 */
int32_t zr_loop_poll(ZrLoop *loop, ZrReadyEvent *out_events, size_t max_events,
                     int32_t max_timeout_ms);

#ifdef __cplusplus
}
#endif

#endif /* Z_RUNTIME_H */
