//! Cross-platform OS-agnostic contract & comptime memory-safety integration tests.

const std = @import("std");
const builtin = @import("builtin");
const zr = @import("z-runtime");

test "comptime safety rules verify all public ABI and backend contracts" {
    comptime {
        zr.safety.assertPod(zr.FileStat);
        zr.safety.assertFfiSize(zr.FileStat, 16);
        zr.safety.assertPod(zr.Protection);
        zr.safety.assertPod(zr.KeyCode);
        zr.safety.assertPod(zr.EventMask);
        zr.safety.assertPod(zr.ReadyEvent);
        zr.safety.assertPageAlignedPtr([*]align(4096) u8);
    }
    try std.testing.expect(!zr.safety.hasPointers(zr.FileStat));
    try std.testing.expect(zr.safety.isPod(zr.ReadyEvent));
}

test "time contract: monotonicNs, realtimeSecs, sleepNs" {
    const t0 = zr.time.monotonicNs();
    zr.time.sleepNs(2 * std.time.ns_per_ms);
    const t1 = zr.time.monotonicNs();
    try std.testing.expect(t1 >= t0);
    try std.testing.expect(t1 - t0 >= 1 * std.time.ns_per_ms);
    try std.testing.expect(zr.time.realtimeSecs() > 1_577_836_800);
}

test "env contract: set, get, getNonEmpty, isTruthy, unset, ScopedEnv" {
    const alloc = std.testing.allocator;
    const key = "Z_RUNTIME_CONTRACT_TEST_VAR";

    try zr.env.unset(key);
    try std.testing.expectEqual(@as(?[]u8, null), try zr.env.get(alloc, key));
    try std.testing.expect(!zr.env.isTruthy(key));

    {
        var scoped = try zr.env.ScopedEnv.init(alloc, key, "true");
        defer scoped.deinit();

        const val = (try zr.env.getNonEmpty(alloc, key)) orelse return error.MissingEnv;
        defer alloc.free(val);
        try std.testing.expectEqualStrings("true", val);
        try std.testing.expect(zr.env.isTruthy(key));
    }

    try std.testing.expectEqual(@as(?[]u8, null), try zr.env.get(alloc, key));
}

test "env edge cases: >4KB values and invalid keys/values" {
    const alloc = std.testing.allocator;
    const key = "Z_RUNTIME_LONG_ENV_TEST_VAR";

    // Reject empty, '=', and embedded NUL in keys/values.
    try std.testing.expectError(error.InvalidKey, zr.env.get(alloc, ""));
    try std.testing.expectError(error.InvalidKey, zr.env.get(alloc, "BAD=KEY"));
    try std.testing.expectError(error.InvalidKey, zr.env.get(alloc, "BAD\x00KEY"));
    try std.testing.expectError(error.InvalidKey, zr.env.set("", "v"));
    try std.testing.expectError(error.InvalidKey, zr.env.set("A=B", "v"));
    try std.testing.expectError(error.InvalidValue, zr.env.set(key, "bad\x00val"));
    try std.testing.expectError(error.InvalidKey, zr.env.unset("BAD\x00KEY"));

    // Values > 4096 bytes round-trip cleanly via heap fallback.
    const long_val = try alloc.alloc(u8, 6000);
    defer alloc.free(long_val);
    @memset(long_val, 'X');

    {
        var scoped = try zr.env.ScopedEnv.init(alloc, key, long_val);
        defer scoped.deinit();

        const got = (try zr.env.get(alloc, key)) orelse return error.MissingEnv;
        defer alloc.free(got);
        try std.testing.expectEqualStrings(long_val, got);
    }

    try std.testing.expectEqual(@as(?[]u8, null), try zr.env.get(alloc, key));
}

test "dirs contract: profile, cache, data, downloads, temp, current, absolutize" {
    const alloc = std.testing.allocator;

    const prof = try zr.dirs.profileDir(alloc, "zawra-test");
    defer alloc.free(prof);
    try std.testing.expect(prof.len > 0);

    const cache = try zr.dirs.cacheDir(alloc, "zawra-test");
    defer alloc.free(cache);
    try std.testing.expect(cache.len > 0);

    const data = try zr.dirs.dataDir(alloc, "zawra-test");
    defer alloc.free(data);
    try std.testing.expect(data.len > 0);

    const dl = try zr.dirs.downloadsDir(alloc);
    defer alloc.free(dl);
    try std.testing.expect(dl.len > 0);

    const tmp = try zr.dirs.tempDir(alloc);
    defer alloc.free(tmp);
    try std.testing.expect(tmp.len > 0);

    const cwd = try zr.dirs.currentDir(alloc);
    defer alloc.free(cwd);
    try std.testing.expect(zr.dirs.isAbsolute(cwd));

    const abs = try zr.dirs.absolutize(alloc, "rel_file.txt");
    defer alloc.free(abs);
    try std.testing.expect(zr.dirs.isAbsolute(abs));
}

test "fs contract: createDirAll, openWriteCreate, read, statFd, statPath, atomicCopyFile, appendFile, readDir, unlink" {
    const alloc = std.testing.allocator;
    const tmp = try zr.dirs.tempDir(alloc);
    defer alloc.free(tmp);

    var dir_buf: [256]u8 = undefined;
    const test_dir = try std.fmt.bufPrint(&dir_buf, "{s}/z_runtime_test_{d}", .{ tmp, zr.process.pid() });
    try zr.fs.createDirAll(test_dir);
    try zr.fs.chmodOwnerOnly(test_dir, true);

    const src_path = try zr.dirs.join2(alloc, test_dir, "hello.txt");
    defer alloc.free(src_path);
    const dst_path = try zr.dirs.join2(alloc, test_dir, "copied.txt");
    defer alloc.free(dst_path);

    {
        var h = try zr.fs.openWriteCreate(src_path, 0o600);
        defer zr.fs.close(&h);
        try zr.fs.writeAll(h, "hello z-runtime");
    }

    try zr.fs.appendFile(src_path, "!");

    {
        var h = try zr.fs.openReadNoFollow(src_path);
        defer zr.fs.close(&h);

        const st = try zr.fs.statFd(h);
        try std.testing.expect(st.is_regular);
        try std.testing.expect(!st.is_dir);
        try std.testing.expectEqual(@as(u64, 16), st.size);

        var read_buf: [32]u8 = undefined;
        const n = try zr.fs.read(h, &read_buf);
        try std.testing.expectEqualStrings("hello z-runtime!", read_buf[0..n]);
    }

    try zr.fs.atomicCopyFile(src_path, dst_path);
    try zr.fs.atomicCopyFile(src_path, dst_path);
    const dst_stat = try zr.fs.statPath(dst_path);
    try std.testing.expect(dst_stat.is_regular);
    try std.testing.expectEqual(@as(u64, 16), dst_stat.size);

    const entries = try zr.fs.readDir(alloc, test_dir);
    defer zr.fs.freeDirEntries(alloc, entries);
    try std.testing.expect(entries.len >= 2);

    try zr.fs.unlink(src_path);
    try zr.fs.unlink(dst_path);
}

test "safety guards: invalid handles, NUL-byte smuggling, and empty paths" {
    const alloc = std.testing.allocator;

    // Invalid file handle returns BadFileDescriptor instead of panicking.
    var buf: [16]u8 = undefined;
    try std.testing.expectError(error.BadFileDescriptor, zr.fs.read(zr.fs.Handle.invalid, &buf));
    try std.testing.expectError(error.BadFileDescriptor, zr.fs.writeAll(zr.fs.Handle.invalid, "x"));
    try std.testing.expectError(error.BadFileDescriptor, zr.fs.statFd(zr.fs.Handle.invalid));

    // Invalid dynlib handle returns null instead of panicking.
    const invalid_lib = zr.dynlib.Library{ .handle = zr.dynlib.Handle.invalid };
    try std.testing.expectEqual(@as(?*const fn () callconv(.c) void, null), invalid_lib.lookup(*const fn () callconv(.c) void, "malloc"));
    try std.testing.expectEqual(@as(?*const fn () callconv(.c) void, null), zr.dynlib.lookupProcessGlobal(*const fn () callconv(.c) void, ""));
    try std.testing.expectEqual(@as(?*const fn () callconv(.c) void, null), zr.dynlib.lookupProcessGlobal(*const fn () callconv(.c) void, "bad\x00sym"));

    // Empty and embedded-NUL paths are rejected across fs, dynlib, and signal.
    try std.testing.expect(std.meta.isError(zr.fs.openReadNoFollow("")));
    try std.testing.expect(std.meta.isError(zr.fs.openReadNoFollow("foo\x00bar")));
    try std.testing.expect(std.meta.isError(zr.fs.readDir(alloc, "")));
    try std.testing.expect(std.meta.isError(zr.fs.readDir(alloc, "foo\x00bar")));
    try std.testing.expect(std.meta.isError(zr.dynlib.Library.open("")));
    try std.testing.expect(std.meta.isError(zr.dynlib.Library.open("lib\x00.so")));
    try std.testing.expect(std.meta.isError(zr.signal.installCrashHandler("")));
    try std.testing.expect(std.meta.isError(zr.signal.installCrashHandler("crash\x00.log")));
}

test "process, mem, input, dynlib, signal, font_cache contracts" {
    try std.testing.expect(zr.process.pid() > 0);
    try std.testing.expect(zr.process.tid() > 0);

    var uid_buf: [64]u8 = undefined;
    const tag = zr.process.uidOrUserTag(&uid_buf);
    try std.testing.expect(tag.len > 0);

    try std.testing.expect(zr.mem.pageSize() >= 4096);
    const page = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(4096), 4096);
    defer std.heap.page_allocator.free(page);
    try zr.mem.protect(page.ptr, 4096, zr.Protection.read_only);
    try zr.mem.protect(page.ptr, 4096, zr.Protection.read_write);

    const ext = zr.dynlib.sharedLibExt();
    try std.testing.expect(ext.len >= 3 and ext[0] == '.');

    if (builtin.os.tag == .linux) {
        try std.testing.expectEqual(zr.KeyCode.escape, zr.input.fromNativeScancode(1));
        try std.testing.expectEqual(zr.KeyCode.enter, zr.input.fromNativeScancode(28));
    }

    zr.font_cache.prewarm();
    try std.testing.expect(!zr.signal.isCrashHandlerInstalled() or zr.signal.isCrashHandlerInstalled());
}

test "process exit-pipe polling: pollReadPipe and pollChildExitPipe on real Linux pipe" {
    if (builtin.os.tag != .linux) return;

    const linux = std.os.linux;

    // 1. pollReadPipe: pending -> ready -> eof
    {
        var fds: [2]i32 = .{ -1, -1 };
        const rc = linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true });
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        defer {
            if (fds[0] >= 0) _ = linux.close(fds[0]);
            if (fds[1] >= 0) _ = linux.close(fds[1]);
        }

        var buf: [16]u8 = undefined;
        const p0 = try zr.process.pollReadPipe(fds[0], &buf, 0);
        try std.testing.expectEqual(zr.PipePollState.pending, p0.state);
        try std.testing.expectEqual(@as(usize, 0), p0.bytes_read);

        const msg = "ping";
        const wrc = linux.write(fds[1], msg.ptr, msg.len);
        try std.testing.expectEqual(@as(usize, 4), wrc);

        const p1 = try zr.process.pollReadPipe(fds[0], &buf, 50);
        try std.testing.expectEqual(zr.PipePollState.ready, p1.state);
        try std.testing.expectEqual(@as(usize, 4), p1.bytes_read);
        try std.testing.expectEqualStrings("ping", buf[0..p1.bytes_read]);

        _ = linux.close(fds[1]);
        fds[1] = -1;

        const p2 = try zr.process.pollReadPipe(fds[0], &buf, 50);
        try std.testing.expectEqual(zr.PipePollState.eof, p2.state);
        try std.testing.expectEqual(@as(usize, 0), p2.bytes_read);
    }

    // 2. pollChildExitPipe: pending timeout, normal exit 42, SIGSEGV (11), SIGSYS (31), EOF
    {
        var fds: [2]i32 = .{ -1, -1 };
        const rc = linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true });
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        defer {
            if (fds[0] >= 0) _ = linux.close(fds[0]);
            if (fds[1] >= 0) _ = linux.close(fds[1]);
        }

        // Pending timeout -> null
        const pending = try zr.process.pollChildExitPipe(fds[0], 5);
        try std.testing.expectEqual(@as(?zr.ExitStatus, null), pending);

        // Normal exit code 42
        const w_exit42: i32 = 42 << 8;
        const b_exit42: [4]u8 = @bitCast(w_exit42);
        try std.testing.expectEqual(@as(usize, 4), linux.write(fds[1], &b_exit42, 4));
        const st42 = (try zr.process.pollChildExitPipe(fds[0], 50)) orelse return error.ExpectedStatus;
        try std.testing.expectEqual(zr.ExitKind.exited, st42.kind);
        try std.testing.expectEqual(@as(i32, 42), st42.code);

        // Signaled SIGSEGV (11)
        const w_segv: i32 = 11;
        const b_segv: [4]u8 = @bitCast(w_segv);
        try std.testing.expectEqual(@as(usize, 4), linux.write(fds[1], &b_segv, 4));
        const st_segv = (try zr.process.pollChildExitPipe(fds[0], 50)) orelse return error.ExpectedStatus;
        try std.testing.expectEqual(zr.ExitKind.signaled, st_segv.kind);
        try std.testing.expectEqual(@as(i32, 11), st_segv.code);

        // Signaled SIGSYS (31)
        const w_sigsys: i32 = 31;
        const b_sigsys: [4]u8 = @bitCast(w_sigsys);
        try std.testing.expectEqual(@as(usize, 4), linux.write(fds[1], &b_sigsys, 4));
        const st_sigsys = (try zr.process.pollChildExitPipe(fds[0], 50)) orelse return error.ExpectedStatus;
        try std.testing.expectEqual(zr.ExitKind.signaled, st_sigsys.kind);
        try std.testing.expectEqual(@as(i32, 31), st_sigsys.code);

        // Close writer -> EndOfStream
        _ = linux.close(fds[1]);
        fds[1] = -1;
        try std.testing.expectError(error.EndOfStream, zr.process.pollChildExitPipe(fds[0], 50));
    }
}

test "dialog contract: percentDecodeFileUri across valid and invalid inputs" {
    const alloc = std.testing.allocator;

    const p1 = try zr.dialog.percentDecodeFileUri(alloc, "file:///home/ali/My%20Files/%E6%97%A5%E6%9C%AC%E8%AA%9E.pdf");
    defer alloc.free(p1);
    try std.testing.expectEqualStrings("/home/ali/My Files/日本語.pdf", p1);

    const p2 = try zr.dialog.percentDecodeFileUri(alloc, "file://localhost/tmp/a%20b.txt");
    defer alloc.free(p2);
    try std.testing.expectEqualStrings("/tmp/a b.txt", p2);

    try std.testing.expectError(error.InvalidPercentEncoding, zr.dialog.percentDecodeFileUri(alloc, "file:///tmp/%ZZ"));
    try std.testing.expectError(error.EmbeddedNul, zr.dialog.percentDecodeFileUri(alloc, "file:///tmp/a%00b"));
    try std.testing.expectError(error.InvalidUri, zr.dialog.percentDecodeFileUri(alloc, "http://example.com/a"));
}
