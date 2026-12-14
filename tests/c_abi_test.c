#include "z_runtime.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <unistd.h>
#endif

static void test_abi_and_time(void) {
    assert(zrt_abi_version() == ZRT_ABI_VERSION);
    assert(zrt_abi_version() == 1u);

    uint64_t t0 = zrt_time_monotonic_ns();
    zrt_time_sleep_ns(1000000ull); /* 1 ms */
    uint64_t t1 = zrt_time_monotonic_ns();
    assert(t1 >= t0);

    uint64_t epoch = zrt_time_realtime_secs();
    assert(epoch > 1577836800ull);
}

static void test_process(void) {
    assert(zrt_process_pid() > 0u);
    assert(zrt_process_tid() > 0ull);

    size_t need = 0;
    assert(zrt_process_uid_or_user_tag(NULL, 0, &need) == ZRT_ERR_BUFFER_TOO_SMALL);
    assert(need > 0);

    char *buf = (char *)malloc(need + 1);
    assert(buf != NULL);

    /* Exact length without room for NUL must still return BUFFER_TOO_SMALL */
    assert(zrt_process_uid_or_user_tag(buf, need, &need) == ZRT_ERR_BUFFER_TOO_SMALL);

    size_t got = 0;
    assert(zrt_process_uid_or_user_tag(buf, need + 1, &got) == ZRT_OK);
    assert(got == need);
    assert(buf[got] == '\0');
    free(buf);

    /* Zero-length writes succeed; NULL with non-zero length fails cleanly */
    assert(zrt_process_write_stdout(NULL, 0) == ZRT_OK);
    assert(zrt_process_write_stderr(NULL, 0) == ZRT_OK);
    assert(zrt_process_write_stdout(NULL, 4) == ZRT_ERR_INVALID_ARG);
    assert(zrt_process_write_stderr(NULL, 4) == ZRT_ERR_INVALID_ARG);
}

static void test_env(void) {
    const char *key = "ZRT_C11_SMOKE_TEST_VAR";
    const char *val = "yes";

    assert(zrt_env_get(NULL, 0, NULL, 0, NULL) == ZRT_ERR_INVALID_ARG);
    assert(zrt_env_set(NULL, 0, val, strlen(val)) == ZRT_ERR_INVALID_ARG);
    assert(zrt_env_unset(NULL, 0) == ZRT_ERR_INVALID_ARG);
    assert(!zrt_env_is_truthy(NULL, 0));

    assert(zrt_env_set(key, strlen(key), val, strlen(val)) == ZRT_OK);
    assert(zrt_env_is_truthy(key, strlen(key)));

    size_t need = 0;
    assert(zrt_env_get(key, strlen(key), NULL, 0, &need) == ZRT_ERR_BUFFER_TOO_SMALL);
    assert(need == strlen(val));

    char buf[32];
    size_t got = 0;
    assert(zrt_env_get_non_empty(key, strlen(key), buf, sizeof(buf), &got) == ZRT_OK);
    assert(got == strlen(val));
    assert(strcmp(buf, val) == 0);

    assert(zrt_env_unset(key, strlen(key)) == ZRT_OK);
    assert(zrt_env_get(key, strlen(key), buf, sizeof(buf), &got) == ZRT_ERR_NOT_FOUND);
    assert(!zrt_env_is_truthy(key, strlen(key)));
}

static void test_dirs(void) {
    char buf[1024];
    size_t len = 0;
    const char *app = "zrt-c-smoke";

    assert(zrt_dirs_profile(NULL, 0, buf, sizeof(buf), &len) == ZRT_ERR_INVALID_ARG);

    assert(zrt_dirs_temp(buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');

    assert(zrt_dirs_current(buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');

    assert(zrt_dirs_profile(app, strlen(app), buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');

    assert(zrt_dirs_cache(app, strlen(app), buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');

    assert(zrt_dirs_data(app, strlen(app), buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');

    assert(zrt_dirs_downloads(buf, sizeof(buf), &len) == ZRT_OK);
    assert(len > 0 && buf[len] == '\0');
}

static void test_fs(void) {
    char tmp[512];
    size_t tmp_len = 0;
    assert(zrt_dirs_temp(tmp, sizeof(tmp), &tmp_len) == ZRT_OK);

    char path_a[640];
    char path_b[640];
    char path_c[640];
    uint32_t pid = zrt_process_pid();
    snprintf(path_a, sizeof(path_a), "%s/zrt_c11_a_%u.txt", tmp, pid);
    snprintf(path_b, sizeof(path_b), "%s/zrt_c11_b_%u.txt", tmp, pid);
    snprintf(path_c, sizeof(path_c), "%s/zrt_c11_c_%u.txt", tmp, pid);

    /* Null / bad-handle safety */
    ZrtFile *f = NULL;
    ZrtFileStat st;
    size_t nread = 0;
    assert(zrt_fs_open_read_nofollow(NULL, 0, &f) == ZRT_ERR_INVALID_ARG);
    assert(zrt_fs_read(NULL, NULL, 0, &nread) == ZRT_ERR_BAD_HANDLE);
    assert(zrt_fs_write_all(NULL, NULL, 0) == ZRT_ERR_BAD_HANDLE);
    assert(zrt_fs_stat_fd(NULL, &st) == ZRT_ERR_BAD_HANDLE);
    zrt_fs_close(NULL);

    /* Create & write */
    assert(zrt_fs_open_write_create(path_a, strlen(path_a), 0600u, &f) == ZRT_OK);
    assert(f != NULL);
    const char *msg = "hello-c11";
    assert(zrt_fs_write_all(f, (const uint8_t *)msg, strlen(msg)) == ZRT_OK);
    zrt_fs_close(f);
    f = NULL;

    /* Append */
    const char *extra = "-zrt";
    assert(zrt_fs_append_file(path_a, strlen(path_a), (const uint8_t *)extra, strlen(extra)) == ZRT_OK);

    /* Open read, stat_fd, read */
    assert(zrt_fs_open_read_nofollow(path_a, strlen(path_a), &f) == ZRT_OK);
    assert(f != NULL);
    assert(zrt_fs_stat_fd(f, &st) == ZRT_OK);
    assert(st.size == 13u);
    assert(st.is_regular == 1u);
    assert(st.is_dir == 0u);

    uint8_t rbuf[32];
    assert(zrt_fs_read(f, rbuf, sizeof(rbuf), &nread) == ZRT_OK);
    assert(nread == 13u);
    assert(memcmp(rbuf, "hello-c11-zrt", 13u) == 0);
    zrt_fs_close(f);

    /* Atomic copy, stat_path, rename, unlink */
    assert(zrt_fs_atomic_copy_file(path_a, strlen(path_a), path_b, strlen(path_b)) == ZRT_OK);
    assert(zrt_fs_stat_path(path_b, strlen(path_b), &st) == ZRT_OK);
    assert(st.size == 13u);

    assert(zrt_fs_rename(path_b, strlen(path_b), path_c, strlen(path_c)) == ZRT_OK);
    assert(zrt_fs_stat_path(path_b, strlen(path_b), &st) == ZRT_ERR_NOT_FOUND);
    assert(zrt_fs_stat_path(path_c, strlen(path_c), &st) == ZRT_OK);

    assert(zrt_fs_unlink(path_a, strlen(path_a)) == ZRT_OK);
    assert(zrt_fs_unlink(path_c, strlen(path_c)) == ZRT_OK);
}

static void test_mem_dynlib_input_log(void) {
    assert(zrt_mem_page_size() >= 4096u);
    assert(zrt_mem_protect(NULL, 4096u, ZRT_PROT_READ) == ZRT_ERR_INVALID_ARG);

    size_t ext_len = 0;
    assert(zrt_dynlib_shared_ext(NULL, 0, &ext_len) == ZRT_ERR_BUFFER_TOO_SMALL);
    char ext[16];
    assert(zrt_dynlib_shared_ext(ext, sizeof(ext), &ext_len) == ZRT_OK);
    assert(ext_len >= 3u && ext[0] == '.' && ext[ext_len] == '\0');
    assert(zrt_dynlib_lookup_global(NULL, 0) == NULL);

    uint16_t kc = zrt_input_from_native_scancode(1u);
    (void)kc;

    zrt_font_cache_prewarm();
    zrt_log_write(ZRT_LOG_DEBUG, "c11", 3, "smoke", 5);
    zrt_log_write(99u, NULL, 0, NULL, 0);
}


static void test_exit_pipe_and_dialog(void) {
    /* zrt_process_decode_wait_status */
    ZrtExitStatus st;
    assert(zrt_process_decode_wait_status(0, NULL) == ZRT_ERR_INVALID_ARG);

    assert(zrt_process_decode_wait_status(42 << 8, &st) == ZRT_OK);
    assert(st.kind == ZRT_EXIT_EXITED);
    assert(st.code == 42);

    assert(zrt_process_decode_wait_status(11, &st) == ZRT_OK);
    assert(st.kind == ZRT_EXIT_SIGNALED);
    assert(st.code == 11);

    assert(zrt_process_decode_wait_status(31, &st) == ZRT_OK);
    assert(st.kind == ZRT_EXIT_SIGNALED);
    assert(st.code == 31);

    /* zrt_dialog_decode_file_uri */
    const char *uri = "file://localhost/tmp/hello%20world.txt";
    size_t ulen = 0;
    assert(zrt_dialog_decode_file_uri(NULL, 0, NULL, 0, NULL) == ZRT_ERR_INVALID_ARG);
    assert(zrt_dialog_decode_file_uri(uri, strlen(uri), NULL, 0, &ulen) == ZRT_ERR_BUFFER_TOO_SMALL);
    assert(ulen == strlen("/tmp/hello world.txt"));

    char ubuf[64];
    assert(zrt_dialog_decode_file_uri(uri, strlen(uri), ubuf, sizeof(ubuf), &ulen) == ZRT_OK);
    assert(ulen == strlen("/tmp/hello world.txt"));
    assert(strcmp(ubuf, "/tmp/hello world.txt") == 0);

    const char *nul_uri = "file:///tmp/bad%00.txt";
    assert(zrt_dialog_decode_file_uri(nul_uri, strlen(nul_uri), ubuf, sizeof(ubuf), &ulen) == ZRT_ERR_INVALID_ARG);

    const char *bad_scheme = "https://example.com/a";
    assert(zrt_dialog_decode_file_uri(bad_scheme, strlen(bad_scheme), ubuf, sizeof(ubuf), &ulen) == ZRT_ERR_INVALID_ARG);

    /* Uppercase FILE:// scheme and unencoded ?query / #fragment rejection */
    const char *upper_uri = "FILE:///tmp/Upper%20File.txt";
    assert(zrt_dialog_decode_file_uri(upper_uri, strlen(upper_uri), ubuf, sizeof(ubuf), &ulen) == ZRT_OK);
    assert(strcmp(ubuf, "/tmp/Upper File.txt") == 0);

    const char *query_uri = "file:///tmp/a.txt?foo=bar";
    assert(zrt_dialog_decode_file_uri(query_uri, strlen(query_uri), ubuf, sizeof(ubuf), &ulen) == ZRT_ERR_INVALID_ARG);

    const char *frag_uri = "file:///tmp/a.txt#section";
    assert(zrt_dialog_decode_file_uri(frag_uri, strlen(frag_uri), ubuf, sizeof(ubuf), &ulen) == ZRT_ERR_INVALID_ARG);

    /* zrt_dialog_open_file single-shot guard: NULL/0 buffer rejected without opening UI */
    bool cancelled = true;
    ulen = 99u;
    assert(zrt_dialog_open_file(NULL, 0, false, false, NULL, 0, &ulen, &cancelled) == ZRT_ERR_INVALID_ARG);
    assert(ulen == 0u);
    assert(!cancelled);
    assert(zrt_dialog_open_file(NULL, 0, false, false, ubuf, 0, &ulen, &cancelled) == ZRT_ERR_INVALID_ARG);

    /* zr_loop negative fd and NULL out_events with max_events > 0 guards */
    ZrLoop *loop = zr_loop_create();
    assert(loop != NULL);
    assert(!zr_loop_add_fd(loop, -1, 1u, ZR_EVENT_READABLE));
    assert(!zr_loop_mod_fd(loop, -1, 1u, ZR_EVENT_READABLE));
    assert(!zr_loop_remove_fd(loop, -1));
    assert(zr_loop_poll(loop, NULL, 16u, 0) == -1);
    assert(zr_loop_poll(loop, NULL, 0u, 0) == 0);
    zr_loop_destroy(loop);

#ifndef _WIN32
    /* Real POSIX pipe test for zrt_process_poll_exit_pipe */
    int fds[2] = { -1, -1 };
    assert(pipe(fds) == 0);

    bool ready = true;
    assert(zrt_process_poll_exit_pipe((int64_t)fds[0], 0, &ready, &st) == ZRT_OK);
    assert(!ready);

    int32_t wstatus = 42 << 8;
    assert(write(fds[1], &wstatus, sizeof(wstatus)) == (ssize_t)sizeof(wstatus));

    assert(zrt_process_poll_exit_pipe((int64_t)fds[0], 50, &ready, &st) == ZRT_OK);
    assert(ready);
    assert(st.kind == ZRT_EXIT_EXITED);
    assert(st.code == 42);

    int32_t sig_status = 11;
    assert(write(fds[1], &sig_status, sizeof(sig_status)) == (ssize_t)sizeof(sig_status));
    assert(zrt_process_poll_exit_pipe((int64_t)fds[0], 50, &ready, &st) == ZRT_OK);
    assert(ready);
    assert(st.kind == ZRT_EXIT_SIGNALED);
    assert(st.code == 11);

    close(fds[1]);
    assert(zrt_process_poll_exit_pipe((int64_t)fds[0], 50, &ready, &st) == ZRT_ERR_IO);
    close(fds[0]);
#endif
}

int main(void) {
    test_abi_and_time();
    test_process();
    test_env();
    test_dirs();
    test_fs();
    test_mem_dynlib_input_log();
    test_exit_pipe_and_dialog();
    printf("c_abi_test: all C11 smoke checks passed\n");
    return 0;
}
