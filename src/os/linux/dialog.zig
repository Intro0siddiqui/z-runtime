//! Linux native file picker backend via XDG Desktop Portal (`org.freedesktop.portal.FileChooser`).
//! Zero link-time GLib/GIO dependency: dynamically loads `libgio-2.0` and `libglib-2.0`
//! at runtime via `dynlib.Library` and returns `error.Unsupported` if unavailable.

const std = @import("std");
const dialog = @import("../../dialog.zig");
const dynlib = @import("../../dynlib.zig");
const process = @import("../../process.zig");
const time = @import("../../time.zig");

pub const Error = error{
    Unsupported,
    PortalFailed,
    InvalidInput,
    OutOfMemory,
};

const GMainContext = opaque {};
const GVariant = opaque {};
const GVariantType = opaque {};
const GDBusConnection = opaque {};

const GVariantBuilder = extern struct {
    u: [16]usize = @splat(0),
};

const GError = extern struct {
    domain: u32,
    code: i32,
    message: ?[*:0]const u8,
};

const GDBusSignalCallback = *const fn (
    connection: ?*GDBusConnection,
    sender_name: ?[*:0]const u8,
    object_path: ?[*:0]const u8,
    interface_name: ?[*:0]const u8,
    signal_name: ?[*:0]const u8,
    parameters: ?*GVariant,
    user_data: ?*anyopaque,
) callconv(.c) void;

const GBusTypeSession: c_int = 2;

const GioApi = struct {
    gio_lib: dynlib.Library,
    glib_lib: dynlib.Library,

    // GLib main context & error
    g_main_context_new: *const fn () callconv(.c) ?*GMainContext,
    g_main_context_unref: *const fn (*GMainContext) callconv(.c) void,
    g_main_context_push_thread_default: *const fn (*GMainContext) callconv(.c) void,
    g_main_context_pop_thread_default: *const fn (*GMainContext) callconv(.c) void,
    g_main_context_iteration: *const fn (*GMainContext, c_int) callconv(.c) c_int,
    g_error_free: *const fn (*GError) callconv(.c) void,

    // GLib GVariant (fixed-arity only, no C varargs)
    g_variant_type_new: *const fn ([*:0]const u8) callconv(.c) ?*GVariantType,
    g_variant_type_free: *const fn (*GVariantType) callconv(.c) void,
    g_variant_builder_init: *const fn (*GVariantBuilder, *const GVariantType) callconv(.c) void,
    g_variant_builder_add_value: *const fn (*GVariantBuilder, *GVariant) callconv(.c) void,
    g_variant_builder_end: *const fn (*GVariantBuilder) callconv(.c) ?*GVariant,
    g_variant_new_string: *const fn ([*:0]const u8) callconv(.c) ?*GVariant,
    g_variant_new_boolean: *const fn (c_int) callconv(.c) ?*GVariant,
    g_variant_new_variant: *const fn (*GVariant) callconv(.c) ?*GVariant,
    g_variant_new_dict_entry: *const fn (*GVariant, *GVariant) callconv(.c) ?*GVariant,
    g_variant_new_tuple: *const fn ([*]const *GVariant, usize) callconv(.c) ?*GVariant,
    g_variant_unref: *const fn (*GVariant) callconv(.c) void,
    g_variant_get_child_value: *const fn (*GVariant, usize) callconv(.c) ?*GVariant,
    g_variant_get_uint32: *const fn (*GVariant) callconv(.c) u32,
    g_variant_get_string: *const fn (*GVariant, ?*usize) callconv(.c) ?[*:0]const u8,
    g_variant_lookup_value: *const fn (*GVariant, [*:0]const u8, ?*const GVariantType) callconv(.c) ?*GVariant,
    g_variant_n_children: *const fn (*GVariant) callconv(.c) usize,

    // GIO D-Bus & GObject
    g_bus_get_sync: *const fn (c_int, ?*anyopaque, *?*GError) callconv(.c) ?*GDBusConnection,
    g_dbus_connection_get_unique_name: *const fn (*GDBusConnection) callconv(.c) ?[*:0]const u8,
    g_dbus_connection_is_closed: *const fn (*GDBusConnection) callconv(.c) c_int,
    g_dbus_connection_signal_subscribe: *const fn (
        *GDBusConnection,
        ?[*:0]const u8,
        ?[*:0]const u8,
        ?[*:0]const u8,
        ?[*:0]const u8,
        ?[*:0]const u8,
        u32,
        GDBusSignalCallback,
        ?*anyopaque,
        ?*anyopaque,
    ) callconv(.c) u32,
    g_dbus_connection_signal_unsubscribe: *const fn (*GDBusConnection, u32) callconv(.c) void,
    g_dbus_connection_call_sync: *const fn (
        *GDBusConnection,
        ?[*:0]const u8,
        [*:0]const u8,
        [*:0]const u8,
        [*:0]const u8,
        ?*GVariant,
        ?*const GVariantType,
        u32,
        c_int,
        ?*anyopaque,
        *?*GError,
    ) callconv(.c) ?*GVariant,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,

    fn load() Error!GioApi {
        var gio_lib = dynlib.Library.open("libgio-2.0.so.0") catch
            dynlib.Library.open("libgio-2.0.so") catch
            return error.Unsupported;
        errdefer gio_lib.close();

        var glib_lib = dynlib.Library.open("libglib-2.0.so.0") catch
            dynlib.Library.open("libglib-2.0.so") catch
            return error.Unsupported;
        errdefer glib_lib.close();

        return .{
            .gio_lib = gio_lib,
            .glib_lib = glib_lib,

            .g_main_context_new = glib_lib.lookup(*const fn () callconv(.c) ?*GMainContext, "g_main_context_new") orelse return error.Unsupported,
            .g_main_context_unref = glib_lib.lookup(*const fn (*GMainContext) callconv(.c) void, "g_main_context_unref") orelse return error.Unsupported,
            .g_main_context_push_thread_default = glib_lib.lookup(*const fn (*GMainContext) callconv(.c) void, "g_main_context_push_thread_default") orelse return error.Unsupported,
            .g_main_context_pop_thread_default = glib_lib.lookup(*const fn (*GMainContext) callconv(.c) void, "g_main_context_pop_thread_default") orelse return error.Unsupported,
            .g_main_context_iteration = glib_lib.lookup(*const fn (*GMainContext, c_int) callconv(.c) c_int, "g_main_context_iteration") orelse return error.Unsupported,
            .g_error_free = glib_lib.lookup(*const fn (*GError) callconv(.c) void, "g_error_free") orelse return error.Unsupported,

            .g_variant_type_new = glib_lib.lookup(*const fn ([*:0]const u8) callconv(.c) ?*GVariantType, "g_variant_type_new") orelse return error.Unsupported,
            .g_variant_type_free = glib_lib.lookup(*const fn (*GVariantType) callconv(.c) void, "g_variant_type_free") orelse return error.Unsupported,
            .g_variant_builder_init = glib_lib.lookup(*const fn (*GVariantBuilder, *const GVariantType) callconv(.c) void, "g_variant_builder_init") orelse return error.Unsupported,
            .g_variant_builder_add_value = glib_lib.lookup(*const fn (*GVariantBuilder, *GVariant) callconv(.c) void, "g_variant_builder_add_value") orelse return error.Unsupported,
            .g_variant_builder_end = glib_lib.lookup(*const fn (*GVariantBuilder) callconv(.c) ?*GVariant, "g_variant_builder_end") orelse return error.Unsupported,
            .g_variant_new_string = glib_lib.lookup(*const fn ([*:0]const u8) callconv(.c) ?*GVariant, "g_variant_new_string") orelse return error.Unsupported,
            .g_variant_new_boolean = glib_lib.lookup(*const fn (c_int) callconv(.c) ?*GVariant, "g_variant_new_boolean") orelse return error.Unsupported,
            .g_variant_new_variant = glib_lib.lookup(*const fn (*GVariant) callconv(.c) ?*GVariant, "g_variant_new_variant") orelse return error.Unsupported,
            .g_variant_new_dict_entry = glib_lib.lookup(*const fn (*GVariant, *GVariant) callconv(.c) ?*GVariant, "g_variant_new_dict_entry") orelse return error.Unsupported,
            .g_variant_new_tuple = glib_lib.lookup(*const fn ([*]const *GVariant, usize) callconv(.c) ?*GVariant, "g_variant_new_tuple") orelse return error.Unsupported,
            .g_variant_unref = glib_lib.lookup(*const fn (*GVariant) callconv(.c) void, "g_variant_unref") orelse return error.Unsupported,
            .g_variant_get_child_value = glib_lib.lookup(*const fn (*GVariant, usize) callconv(.c) ?*GVariant, "g_variant_get_child_value") orelse return error.Unsupported,
            .g_variant_get_uint32 = glib_lib.lookup(*const fn (*GVariant) callconv(.c) u32, "g_variant_get_uint32") orelse return error.Unsupported,
            .g_variant_get_string = glib_lib.lookup(*const fn (*GVariant, ?*usize) callconv(.c) ?[*:0]const u8, "g_variant_get_string") orelse return error.Unsupported,
            .g_variant_lookup_value = glib_lib.lookup(*const fn (*GVariant, [*:0]const u8, ?*const GVariantType) callconv(.c) ?*GVariant, "g_variant_lookup_value") orelse return error.Unsupported,
            .g_variant_n_children = glib_lib.lookup(*const fn (*GVariant) callconv(.c) usize, "g_variant_n_children") orelse return error.Unsupported,

            .g_bus_get_sync = gio_lib.lookup(*const fn (c_int, ?*anyopaque, *?*GError) callconv(.c) ?*GDBusConnection, "g_bus_get_sync") orelse return error.Unsupported,
            .g_dbus_connection_get_unique_name = gio_lib.lookup(*const fn (*GDBusConnection) callconv(.c) ?[*:0]const u8, "g_dbus_connection_get_unique_name") orelse return error.Unsupported,
            .g_dbus_connection_is_closed = gio_lib.lookup(*const fn (*GDBusConnection) callconv(.c) c_int, "g_dbus_connection_is_closed") orelse return error.Unsupported,
            .g_dbus_connection_signal_subscribe = gio_lib.lookup(*const fn (
                *GDBusConnection,
                ?[*:0]const u8,
                ?[*:0]const u8,
                ?[*:0]const u8,
                ?[*:0]const u8,
                ?[*:0]const u8,
                u32,
                GDBusSignalCallback,
                ?*anyopaque,
                ?*anyopaque,
            ) callconv(.c) u32, "g_dbus_connection_signal_subscribe") orelse return error.Unsupported,
            .g_dbus_connection_signal_unsubscribe = gio_lib.lookup(*const fn (*GDBusConnection, u32) callconv(.c) void, "g_dbus_connection_signal_unsubscribe") orelse return error.Unsupported,
            .g_dbus_connection_call_sync = gio_lib.lookup(*const fn (
                *GDBusConnection,
                ?[*:0]const u8,
                [*:0]const u8,
                [*:0]const u8,
                [*:0]const u8,
                ?*GVariant,
                ?*const GVariantType,
                u32,
                c_int,
                ?*anyopaque,
                *?*GError,
            ) callconv(.c) ?*GVariant, "g_dbus_connection_call_sync") orelse return error.Unsupported,
            .g_object_unref = gio_lib.lookup(*const fn (*anyopaque) callconv(.c) void, "g_object_unref") orelse
                dynlib.lookupProcessGlobal(*const fn (*anyopaque) callconv(.c) void, "g_object_unref") orelse
                return error.Unsupported,
        };
    }

    fn close(self: *GioApi) void {
        self.glib_lib.close();
        self.gio_lib.close();
    }
};

const PortalResponseState = struct {
    api: *const GioApi,
    allocator: std.mem.Allocator,
    done: bool = false,
    cancelled: bool = true,
    failed: bool = false,
    oom: bool = false,
    paths: std.ArrayList([]u8) = .empty,
};

fn onNameOwnerChanged(
    _: ?*GDBusConnection,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    parameters: ?*GVariant,
    user_data: ?*anyopaque,
) callconv(.c) void {
    const raw_ud = user_data orelse return;
    const state: *PortalResponseState = @ptrCast(@alignCast(raw_ud));
    const params = parameters orelse return;
    const api = state.api;

    // org.freedesktop.DBus::NameOwnerChanged signature: (name: s, old_owner: s, new_owner: s)
    if (api.g_variant_n_children(params) < 3) return;
    const new_owner_v = api.g_variant_get_child_value(params, 2) orelse return;
    defer api.g_variant_unref(new_owner_v);

    var new_owner_len: usize = 0;
    _ = api.g_variant_get_string(new_owner_v, &new_owner_len) orelse return;
    if (new_owner_len == 0) {
        state.failed = true;
        state.done = true;
    }
}

fn onPortalResponse(
    _: ?*GDBusConnection,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    _: ?[*:0]const u8,
    parameters: ?*GVariant,
    user_data: ?*anyopaque,
) callconv(.c) void {
    const raw_ud = user_data orelse return;
    const state: *PortalResponseState = @ptrCast(@alignCast(raw_ud));
    defer state.done = true;

    const params = parameters orelse {
        state.failed = true;
        return;
    };
    const api = state.api;

    if (api.g_variant_n_children(params) < 2) {
        state.failed = true;
        return;
    }

    const resp_v = api.g_variant_get_child_value(params, 0) orelse {
        state.failed = true;
        return;
    };
    defer api.g_variant_unref(resp_v);

    const response_code = api.g_variant_get_uint32(resp_v);
    if (response_code == 1) {
        state.cancelled = true;
        return;
    }
    if (response_code != 0) {
        state.failed = true;
        return;
    }

    state.cancelled = false;
    const results_v = api.g_variant_get_child_value(params, 1) orelse return;
    defer api.g_variant_unref(results_v);

    const uris_v = api.g_variant_lookup_value(results_v, "uris", null) orelse return;
    defer api.g_variant_unref(uris_v);

    const count = api.g_variant_n_children(uris_v);
    var idx: usize = 0;
    while (idx < count) : (idx += 1) {
        const item_v = api.g_variant_get_child_value(uris_v, idx) orelse continue;
        defer api.g_variant_unref(item_v);

        var str_len: usize = 0;
        const cstr = api.g_variant_get_string(item_v, &str_len) orelse continue;
        const uri_slice = cstr[0..str_len];

        const decoded = dialog.percentDecodeFileUri(state.allocator, uri_slice) catch |err| {
            if (err == error.OutOfMemory) {
                state.oom = true;
                return;
            }
            continue;
        };
        state.paths.append(state.allocator, decoded) catch {
            state.allocator.free(decoded);
            state.oom = true;
            return;
        };
    }
}

fn addDictStringEntry(api: *const GioApi, builder: *GVariantBuilder, key: [*:0]const u8, val: [*:0]const u8) Error!void {
    const k = api.g_variant_new_string(key) orelse return error.OutOfMemory;
    const v_inner = api.g_variant_new_string(val) orelse {
        api.g_variant_unref(k);
        return error.OutOfMemory;
    };
    const v = api.g_variant_new_variant(v_inner) orelse {
        api.g_variant_unref(k);
        api.g_variant_unref(v_inner);
        return error.OutOfMemory;
    };
    const entry = api.g_variant_new_dict_entry(k, v) orelse {
        api.g_variant_unref(k);
        api.g_variant_unref(v);
        return error.OutOfMemory;
    };
    api.g_variant_builder_add_value(builder, entry);
}

fn addDictBoolEntry(api: *const GioApi, builder: *GVariantBuilder, key: [*:0]const u8, val: bool) Error!void {
    const k = api.g_variant_new_string(key) orelse return error.OutOfMemory;
    const v_inner = api.g_variant_new_boolean(if (val) 1 else 0) orelse {
        api.g_variant_unref(k);
        return error.OutOfMemory;
    };
    const v = api.g_variant_new_variant(v_inner) orelse {
        api.g_variant_unref(k);
        api.g_variant_unref(v_inner);
        return error.OutOfMemory;
    };
    const entry = api.g_variant_new_dict_entry(k, v) orelse {
        api.g_variant_unref(k);
        api.g_variant_unref(v);
        return error.OutOfMemory;
    };
    api.g_variant_builder_add_value(builder, entry);
}

pub fn openFile(allocator: std.mem.Allocator, opts: dialog.OpenFileOptions) Error!dialog.OpenFileResult {
    if (std.mem.indexOfScalar(u8, opts.title, 0) != null or !std.unicode.utf8ValidateSlice(opts.title)) {
        return error.InvalidInput;
    }
    if (opts.parent_window) |pw| {
        if (std.mem.indexOfScalar(u8, pw, 0) != null or !std.unicode.utf8ValidateSlice(pw)) {
            return error.InvalidInput;
        }
    }

    var api = try GioApi.load();
    defer api.close();

    const ctx = api.g_main_context_new() orelse return error.OutOfMemory;
    defer api.g_main_context_unref(ctx);

    api.g_main_context_push_thread_default(ctx);
    defer api.g_main_context_pop_thread_default(ctx);

    var gerr: ?*GError = null;
    const conn = api.g_bus_get_sync(GBusTypeSession, null, &gerr) orelse {
        if (gerr) |e| api.g_error_free(e);
        return error.Unsupported;
    };
    defer api.g_object_unref(@ptrCast(conn));
    if (gerr) |e| {
        api.g_error_free(e);
        gerr = null;
    }

    const unique_name_cstr = api.g_dbus_connection_get_unique_name(conn) orelse return error.Unsupported;
    const unique_name = std.mem.span(unique_name_cstr);
    if (unique_name.len == 0) return error.Unsupported;

    // Sanitize sender name: strip leading ':' and replace '.' with '_'.
    var sender_buf: [256]u8 = undefined;
    const start_idx: usize = if (unique_name[0] == ':') 1 else 0;
    const sender_src = unique_name[start_idx..];
    if (sender_src.len > sender_buf.len) return error.PortalFailed;
    for (sender_src, 0..) |ch, i| {
        sender_buf[i] = if (ch == '.') '_' else ch;
    }
    const sender_len = sender_src.len;

    var token_buf: [64]u8 = undefined;
    const token = std.fmt.bufPrint(&token_buf, "zrt_{d}_{d}", .{ process.pid(), time.monotonicNs() }) catch return error.PortalFailed;
    if (token.len >= token_buf.len) return error.PortalFailed;
    token_buf[token.len] = 0;
    const token_z = token_buf[0..token.len :0];

    var req_path_buf: [512]u8 = undefined;
    const expected_req_path = std.fmt.bufPrint(
        &req_path_buf,
        "/org/freedesktop/portal/desktop/request/{s}/{s}",
        .{ sender_buf[0..sender_len], token_z },
    ) catch return error.PortalFailed;
    if (expected_req_path.len >= req_path_buf.len) return error.PortalFailed;
    req_path_buf[expected_req_path.len] = 0;
    const expected_req_path_z = req_path_buf[0..expected_req_path.len :0];

    var state = PortalResponseState{
        .api = &api,
        .allocator = allocator,
    };
    errdefer {
        for (state.paths.items) |p| allocator.free(p);
        state.paths.deinit(allocator);
    }

    var sub_id = api.g_dbus_connection_signal_subscribe(
        conn,
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Request",
        "Response",
        expected_req_path_z.ptr,
        null,
        0,
        onPortalResponse,
        @ptrCast(&state),
        null,
    );
    if (sub_id == 0) return error.PortalFailed;
    defer if (sub_id != 0) api.g_dbus_connection_signal_unsubscribe(conn, sub_id);

    const owner_sub_id = api.g_dbus_connection_signal_subscribe(
        conn,
        "org.freedesktop.DBus",
        "org.freedesktop.DBus",
        "NameOwnerChanged",
        "/org/freedesktop/DBus",
        "org.freedesktop.portal.Desktop",
        0,
        onNameOwnerChanged,
        @ptrCast(&state),
        null,
    );
    if (owner_sub_id == 0) return error.PortalFailed;
    defer api.g_dbus_connection_signal_unsubscribe(conn, owner_sub_id);

    // Allocate C strings before building GVariant options so options_v cannot leak on OOM.
    const parent_z = try dupeZ(allocator, opts.parent_window orelse "");
    defer allocator.free(parent_z);
    const title_z = try dupeZ(allocator, opts.title);
    defer allocator.free(title_z);

    // Build parameters tuple: (parent_window: s, title: s, options: a{sv})
    const dict_type = api.g_variant_type_new("a{sv}") orelse return error.OutOfMemory;
    defer api.g_variant_type_free(dict_type);

    var builder: GVariantBuilder = .{};
    api.g_variant_builder_init(&builder, dict_type);
    try addDictStringEntry(&api, &builder, "handle_token", token_z.ptr);
    try addDictBoolEntry(&api, &builder, "multiple", opts.multiple);
    try addDictBoolEntry(&api, &builder, "directory", opts.directory);

    const options_v = api.g_variant_builder_end(&builder) orelse return error.OutOfMemory;

    const parent_v = api.g_variant_new_string(parent_z.ptr) orelse {
        api.g_variant_unref(options_v);
        return error.OutOfMemory;
    };
    const title_v = api.g_variant_new_string(title_z.ptr) orelse {
        api.g_variant_unref(parent_v);
        api.g_variant_unref(options_v);
        return error.OutOfMemory;
    };

    const tuple_children = [3]*GVariant{ parent_v, title_v, options_v };
    const params_v = api.g_variant_new_tuple(&tuple_children, tuple_children.len) orelse {
        api.g_variant_unref(parent_v);
        api.g_variant_unref(title_v);
        api.g_variant_unref(options_v);
        return error.OutOfMemory;
    };

    // g_dbus_connection_call_sync sinks the floating params_v reference.
    const reply = api.g_dbus_connection_call_sync(
        conn,
        "org.freedesktop.portal.Desktop",
        "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.FileChooser",
        "OpenFile",
        params_v,
        null,
        0,
        30_000,
        null,
        &gerr,
    ) orelse {
        if (gerr) |e| api.g_error_free(e);
        return error.PortalFailed;
    };
    defer api.g_variant_unref(reply);
    if (gerr) |e| {
        api.g_error_free(e);
        gerr = null;
    }

    // If an older portal returned a different request object path, re-subscribe to it.
    if (api.g_variant_n_children(reply) >= 1) {
        if (api.g_variant_get_child_value(reply, 0)) |actual_path_v| {
            defer api.g_variant_unref(actual_path_v);
            var actual_len: usize = 0;
            if (api.g_variant_get_string(actual_path_v, &actual_len)) |actual_cstr| {
                const actual_slice = actual_cstr[0..actual_len];
                if (!std.mem.eql(u8, actual_slice, expected_req_path_z)) {
                    if (sub_id != 0) api.g_dbus_connection_signal_unsubscribe(conn, sub_id);
                    sub_id = api.g_dbus_connection_signal_subscribe(
                        conn,
                        "org.freedesktop.portal.Desktop",
                        "org.freedesktop.portal.Request",
                        "Response",
                        actual_cstr,
                        null,
                        0,
                        onPortalResponse,
                        @ptrCast(&state),
                        null,
                    );
                    if (sub_id == 0) return error.PortalFailed;
                }
            }
        }
    }

    while (!state.done) {
        if (api.g_dbus_connection_is_closed(conn) != 0) {
            state.failed = true;
            break;
        }
        _ = api.g_main_context_iteration(ctx, 1);
    }

    if (state.oom) return error.OutOfMemory;
    if (state.failed) return error.PortalFailed;

    if (state.cancelled) {
        for (state.paths.items) |p| allocator.free(p);
        state.paths.deinit(allocator);
        return .{ .cancelled = true, .paths = &.{} };
    }

    const owned = try state.paths.toOwnedSlice(allocator);
    return .{ .cancelled = false, .paths = owned };
}

/// Zig 0.17 removed `Allocator.dupeZ`; duplicate `s` with a trailing NUL.
fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const dup = try allocator.dupe(u8, s);
    defer allocator.free(dup);
    const z = try allocator.alloc(u8, dup.len + 1);
    @memcpy(z[0..dup.len], dup);
    z[dup.len] = 0;
    return z[0..dup.len :0];
}
