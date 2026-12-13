//! Linux XDG standard directories & current working directory backend.

const std = @import("std");
const linux = std.os.linux;
const env = @import("env.zig");

fn join2(allocator: std.mem.Allocator, a: []const u8, b: []const u8) ![]u8 {
    if (a.len == 0) return allocator.dupe(u8, b);
    if (b.len == 0) return allocator.dupe(u8, a);
    if (a[a.len - 1] == '/') {
        return std.mem.concat(allocator, u8, &.{ a, b });
    }
    return std.mem.concat(allocator, u8, &.{ a, "/", b });
}

fn xdgAppDir(
    allocator: std.mem.Allocator,
    xdg_var: []const u8,
    home_subpath: []const u8,
    app_name: []const u8,
) ![]u8 {
    if (try env.get(allocator, xdg_var)) |xdg| {
        defer allocator.free(xdg);
        if (xdg.len > 0) {
            return join2(allocator, xdg, app_name);
        }
    }

    if (try env.get(allocator, "HOME")) |home| {
        defer allocator.free(home);
        if (home.len > 0) {
            const base = try join2(allocator, home, home_subpath);
            defer allocator.free(base);
            return join2(allocator, base, app_name);
        }
    }

    return error.HomeNotFound;
}

/// Returns `$XDG_CONFIG_HOME/<app>` or `$HOME/.config/<app>`.
pub fn profileDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return xdgAppDir(allocator, "XDG_CONFIG_HOME", ".config", app_name);
}

/// Returns `$XDG_CACHE_HOME/<app>` or `$HOME/.cache/<app>`.
pub fn cacheDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return xdgAppDir(allocator, "XDG_CACHE_HOME", ".cache", app_name);
}

/// Returns `$XDG_DATA_HOME/<app>` or `$HOME/.local/share/<app>`.
pub fn dataDir(allocator: std.mem.Allocator, app_name: []const u8) ![]u8 {
    return xdgAppDir(allocator, "XDG_DATA_HOME", ".local/share", app_name);
}

/// Returns `$XDG_DOWNLOAD_DIR` or `$HOME/Downloads`.
pub fn downloadsDir(allocator: std.mem.Allocator) ![]u8 {
    if (try env.get(allocator, "XDG_DOWNLOAD_DIR")) |dl| {
        if (dl.len > 0) return dl;
        allocator.free(dl);
    }

    if (try env.get(allocator, "HOME")) |home| {
        defer allocator.free(home);
        if (home.len > 0) {
            return join2(allocator, home, "Downloads");
        }
    }

    return error.HomeNotFound;
}

/// Returns `$TMPDIR` (if non-empty) or `"/tmp"`.
pub fn tempDir(allocator: std.mem.Allocator) ![]u8 {
    if (try env.get(allocator, "TMPDIR")) |tmp| {
        if (tmp.len > 0) return tmp;
        allocator.free(tmp);
    }
    return allocator.dupe(u8, "/tmp");
}

/// Returns the current working directory via `std.os.linux.getcwd`.
pub fn currentDir(allocator: std.mem.Allocator) ![]u8 {
    var buf: [4096]u8 = undefined;
    const rc = linux.getcwd(&buf, buf.len);
    switch (linux.errno(rc)) {
        .SUCCESS => {
            const cwd = std.mem.sliceTo(&buf, 0);
            return allocator.dupe(u8, cwd);
        },
        .RANGE => return error.NameTooLong,
        .ACCES => return error.AccessDenied,
        .NOENT => return error.FileNotFound,
        else => return error.Unexpected,
    }
}
