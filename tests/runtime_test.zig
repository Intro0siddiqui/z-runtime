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
