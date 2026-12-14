#include "z_runtime.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

int main(void) {
    test_abi_and_time();
    test_process();
    test_env();
    test_dirs();
    test_fs();
    test_mem_dynlib_input_log();
    printf("c_abi_test: all C11 smoke checks passed\n");
    return 0;
}
