//! z-runtime Comptime Memory-Safety Rules & Verification Engine
//!
//! Enforces memory-safety, ABI layout, handle-ownership, bounded-buffer,
//! escape-analysis, and cross-OS backend-contract invariants at compile time
//! via the Zig compiler (`@compileError` on any violation, zero runtime cost).
//!
//! ## Comptime Memory-Safety Rules
//! 1. **Rule 1 — Pointer-Free Value & Cross-Boundary Types (`assertNoPointers`)**:
//!    Types crossing OS/FFI/IPC boundaries or returned from scratch scopes must
//!    contain zero raw pointers, slices, optional pointers, opaque pointers, or
//!    `std.mem.Allocator` handles.
//! 2. **Rule 2 — Plain-Old-Data & C ABI Layout (`assertPod`, `assertFfiSafe`)**:
//!    FFI/wire structs must be `extern` or `packed`, non-zero-sized, and
//!    completely pointer-free (or explicitly verified for C ABI safety).
//! 3. **Rule 3 — Nominal Owned Handle Typestate (`OwnedHandle`)**:
//!    OS handles (FDs, Win32 HANDLEs, dynamic library handles) are wrapped in
//!    distinct nominal types per resource tag so handles from different
//!    subsystems can never be mixed or silently forged from raw integers.
//! 4. **Rule 4 — Bounded Stack Buffers (`BoundedBuf`)**:
//!    Fixed-capacity stack storage with explicit bounds and null-terminated
//!    views for async-signal-safe logging and syscall path/env formatting
//!    without heap allocation or unchecked pointer arithmetic.
//! 5. **Rule 5 — Escape-Proof Scratch Scopes (`withScratch`)**:
//!    Statically forbids returning pointers/slices or passing mutable
//!    pointer-carrying out-parameters or allocators into scratch work functions.
//! 6. **Rule 6 — Comptime OS Backend Contract Enforcement (`verifyBackend`)**:
//!    Verifies at compile time that every OS backend (`linux`, `macos`,
//!    `windows`) implements all required declarations and that no public
//!    backend signature leaks raw C pointers (`[*c]T`).
//! 7. **Rule 7 — Memory Protection & Alignment Guards (`assertPageAlignedPtr`)**:
//!    Ensures page-aligned pointer types and non-zero sizes for virtual memory
//!    protection operations.

const std = @import("std");

// ============================================================================
// Rule 1: Pointer-Reachability Verification
// ============================================================================

/// Recursively inspects `T` at comptime and returns a diagnostic string if any
/// pointer (`*T`, `[*]T`, `[*c]T`, `[]T`, `?*anyopaque`), opaque/frame type,
/// or `std.mem.Allocator` is reachable from `T`. Returns `null` if pointer-free.
fn pointerDiagnostic(comptime T: type) ?[]const u8 {
    if (T == std.mem.Allocator) {
        return "type 'std.mem.Allocator' is forbidden";
    }

    return switch (@typeInfo(T)) {
        .pointer => "pointer type '" ++ @typeName(T) ++ "' is forbidden",
        .optional => |opt| pointerDiagnostic(opt.child),
        .array => |arr| pointerDiagnostic(arr.child),
        .vector => |vec| pointerDiagnostic(vec.child),
        .error_union => |eu| pointerDiagnostic(eu.payload),
        .@"struct" => |st| {
            inline for (st.field_names, st.field_types) |field_name, field_type| {
                if (comptime pointerDiagnostic(field_type)) |msg| {
                    return "field '" ++ field_name ++ "' in '" ++ @typeName(T) ++ "': " ++ msg;
                }
            }
            return null;
        },
        .@"union" => |un| {
            inline for (un.field_names, un.field_types) |field_name, field_type| {
                if (comptime pointerDiagnostic(field_type)) |msg| {
                    return "union field '" ++ field_name ++ "' in '" ++ @typeName(T) ++ "': " ++ msg;
                }
            }
            return null;
        },
        .@"opaque" => "opaque type '" ++ @typeName(T) ++ "' is forbidden",
        .spirv => "spirv type '" ++ @typeName(T) ++ "' is forbidden",
        .frame, .@"anyframe" => "async frame type '" ++ @typeName(T) ++ "' is forbidden",
        .void,
        .bool,
        .noreturn,
        .int,
        .float,
        .comptime_int,
        .comptime_float,
        .null,
        .undefined,
        .enum_literal,
        .@"enum",
        .error_set,
        .type,
        .@"fn",
        => null,
    };
}

/// Returns `true` at comptime if any pointer or `std.mem.Allocator` is
/// reachable from `T`.
pub fn hasPointers(comptime T: type) bool {
    return comptime pointerDiagnostic(T) != null;
}

/// Rule 1: Emits `@compileError` if any pointer or `std.mem.Allocator` is
/// reachable from `T`.
pub fn assertNoPointers(comptime T: type) void {
    if (comptime pointerDiagnostic(T)) |msg| {
        @compileError("z-runtime safety [Rule 1 - NoPointers] failed: " ++ msg);
    }
}

// ============================================================================
// Rule 2: POD & C ABI / FFI Layout Verification
// ============================================================================

fn podDiagnostic(comptime T: type) ?[]const u8 {
    if (comptime pointerDiagnostic(T)) |msg| {
        return msg;
    }

    return switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum" => if (@sizeOf(T) == 0)
            "type '" ++ @typeName(T) ++ "' is zero-sized (must have @sizeOf(T) > 0)"
        else
            null,
        .array => |arr| blk: {
            if (comptime podDiagnostic(arr.child)) |msg| break :blk msg;
            if (@sizeOf(T) == 0) {
                break :blk "type '" ++ @typeName(T) ++ "' is zero-sized (must have @sizeOf(T) > 0)";
            }
            break :blk null;
        },
        .vector => |vec| blk: {
            if (comptime podDiagnostic(vec.child)) |msg| break :blk msg;
            if (@sizeOf(T) == 0) {
                break :blk "type '" ++ @typeName(T) ++ "' is zero-sized (must have @sizeOf(T) > 0)";
            }
            break :blk null;
        },
        .@"struct" => |st| blk: {
            if (st.layout != .@"extern" and st.layout != .@"packed") {
                break :blk "struct '" ++ @typeName(T) ++ "' must be 'extern struct' or 'packed struct'";
            }
            if (@sizeOf(T) == 0) {
                break :blk "struct '" ++ @typeName(T) ++ "' is zero-sized";
            }
            inline for (st.field_names, st.field_types) |field_name, field_type| {
                if (comptime podDiagnostic(field_type)) |msg| {
                    break :blk "field '" ++ field_name ++ "' in '" ++ @typeName(T) ++ "': " ++ msg;
                }
            }
            break :blk null;
        },
        .@"union" => |un| blk: {
            if (un.layout != .@"extern" and un.layout != .@"packed") {
                break :blk "union '" ++ @typeName(T) ++ "' must be 'extern union' or 'packed union'";
            }
            if (un.tag_type != null) {
                break :blk "tagged union '" ++ @typeName(T) ++ "' is not POD";
            }
            if (@sizeOf(T) == 0) {
                break :blk "union '" ++ @typeName(T) ++ "' is zero-sized";
            }
            inline for (un.field_names, un.field_types) |field_name, field_type| {
                if (comptime podDiagnostic(field_type)) |msg| {
                    break :blk "union field '" ++ field_name ++ "' in '" ++ @typeName(T) ++ "': " ++ msg;
                }
            }
            break :blk null;
        },
        else => "type '" ++ @typeName(T) ++ "' is not a valid POD/FFI layout type",
    };
}

pub fn isPod(comptime T: type) bool {
    return comptime podDiagnostic(T) == null;
}

/// Rule 2: Emits `@compileError` if `T` is not a valid POD (`extern`/`packed`,
/// non-zero-sized, pointer-free) type.
pub fn assertPod(comptime T: type) void {
    if (comptime podDiagnostic(T)) |msg| {
        @compileError("z-runtime safety [Rule 2 - POD] failed: " ++ msg);
    }
}

/// Rule 2b: Verifies a type is POD and matches an expected exact byte size for
/// C ABI stability.
pub fn assertFfiSize(comptime T: type, comptime expected_bytes: usize) void {
    comptime {
        assertPod(T);
        if (@sizeOf(T) != expected_bytes) {
            @compileError(std.fmt.comptimePrint(
                "z-runtime safety [Rule 2 - FFI Size] failed: '{s}' is {d} bytes, expected {d}",
                .{ @typeName(T), @sizeOf(T), expected_bytes },
            ));
        }
    }
}

// ============================================================================
// Rule 3: Nominal Owned Handle Typestate
// ============================================================================

/// Zero-cost nominal handle wrapper tagged by a distinct marker type `Tag`.
/// Prevents mixing OS handles across subsystems (e.g., `FileHandle` vs
/// `DynLibHandle`) and tracks closed/invalidated state via `take()`/`invalidate()`.
pub fn OwnedHandle(comptime Tag: type, comptime Raw: type, comptime invalid_value: Raw) type {
    return struct {
        const Self = @This();
        pub const tag_type = Tag;
        pub const raw_type = Raw;
        pub const invalid: Self = .{ ._raw = invalid_value };

        _raw: Raw,

        pub inline fn fromRaw(raw_val: Raw) Self {
            return .{ ._raw = raw_val };
        }

        pub inline fn isValid(self: Self) bool {
            return self._raw != invalid_value;
        }

        pub inline fn raw(self: Self) Raw {
            std.debug.assert(self.isValid());
            return self._raw;
        }

        /// Consumes and invalidates the handle, returning the raw OS value for
        /// closing. Prevents accidental double-close in debug/release-safe builds.
        pub inline fn take(self: *Self) ?Raw {
            if (!self.isValid()) return null;
            const v = self._raw;
            self._raw = invalid_value;
            return v;
        }
    };
}

// ============================================================================
// Rule 4: Bounded Stack Buffer (Zero-Heap, Signal-Safe, Sentinel-Safe)
// ============================================================================

/// Fixed-capacity stack buffer with compile-time capacity verification (`N > 0`)
/// and guaranteed null-termination space (`N + 1` bytes) for safe C/OS calls.
pub fn BoundedBuf(comptime capacity: usize) type {
    comptime {
        if (capacity == 0) {
            @compileError("z-runtime safety [Rule 4 - BoundedBuf]: capacity must be > 0");
        }
    }
    return struct {
        const Self = @This();
        pub const max_len: usize = capacity;

        data: [capacity + 1]u8 = @splat(0),
        len: usize = 0,

        pub fn init() Self {
            return .{};
        }

        pub fn fromSlice(src: []const u8) error{BufferOverflow}!Self {
            var self = Self.init();
            try self.appendSlice(src);
            return self;
        }

        /// Copies `src` into a NUL-terminated stack buffer while rejecting empty
        /// inputs and embedded NUL bytes (`0x00`) to prevent C-string smuggling.
        pub fn fromCStrSlice(src: []const u8) error{ BufferOverflow, InvalidInput }!Self {
            if (src.len == 0 or std.mem.indexOfScalar(u8, src, 0) != null) {
                return error.InvalidInput;
            }
            return Self.fromSlice(src);
        }

        pub fn appendByte(self: *Self, b: u8) error{BufferOverflow}!void {
            if (self.len >= capacity) return error.BufferOverflow;
            self.data[self.len] = b;
            self.len += 1;
            self.data[self.len] = 0;
        }

        pub fn appendSlice(self: *Self, bytes: []const u8) error{BufferOverflow}!void {
            if (bytes.len > capacity - self.len) return error.BufferOverflow;
            @memcpy(self.data[self.len..][0..bytes.len], bytes);
            self.len += bytes.len;
            self.data[self.len] = 0;
        }

        pub fn clear(self: *Self) void {
            self.len = 0;
            self.data[0] = 0;
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.data[0..self.len];
        }

        pub fn sliceZ(self: *const Self) [:0]const u8 {
            return self.data[0..self.len :0];
        }
    };
}

// ============================================================================
// Rule 5: Escape-Proof Scratch Scope
// ============================================================================

fn fnReturnType(comptime Fn: type) type {
    return switch (@typeInfo(Fn)) {
        .@"fn" => |info| info.return_type orelse @compileError("function has no concrete return type"),
        else => @compileError("expected function type, got '" ++ @typeName(Fn) ++ "'"),
    };
}

/// Rule 5a: Statically forbids `Fn` from returning any pointer, slice, or allocator.
pub fn assertNoEscapeReturn(comptime Fn: type) void {
    const Ret = fnReturnType(Fn);
    if (comptime pointerDiagnostic(Ret)) |msg| {
        @compileError("z-runtime safety [Rule 5 - NoEscapeReturn] failed for '" ++ @typeName(Fn) ++ "': " ++ msg);
    }
}

fn safeScratchArgDiagnostic(comptime T: type) ?[]const u8 {
    if (T == std.mem.Allocator) {
        return "passing 'std.mem.Allocator' into scratch work is forbidden";
    }
    return switch (@typeInfo(T)) {
        .pointer => |ptr| blk: {
            if (!ptr.attrs.@"const") {
                if (comptime pointerDiagnostic(ptr.child)) |msg| {
                    break :blk "mutable out-parameter '" ++ @typeName(T) ++ "' can capture scratch pointers (" ++ msg ++ ")";
                }
            } else {
                if (comptime safeScratchArgDiagnostic(ptr.child)) |msg| {
                    break :blk "const pointer '" ++ @typeName(T) ++ "' reaches unsafe scratch arg (" ++ msg ++ ")";
                }
            }
            break :blk null;
        },
        .optional => |opt| safeScratchArgDiagnostic(opt.child),
        .array => |arr| safeScratchArgDiagnostic(arr.child),
        .error_union => |eu| safeScratchArgDiagnostic(eu.payload),
        .@"struct" => |st| {
            inline for (st.field_names, st.field_types) |field_name, field_type| {
                if (comptime safeScratchArgDiagnostic(field_type)) |msg| {
                    return "arg field '" ++ field_name ++ "': " ++ msg;
                }
            }
            return null;
        },
        .@"union" => |un| {
            inline for (un.field_names, un.field_types) |field_name, field_type| {
                if (comptime safeScratchArgDiagnostic(field_type)) |msg| {
                    return "arg union field '" ++ field_name ++ "': " ++ msg;
                }
            }
            return null;
        },
        else => null,
    };
}

/// Returns `true` at comptime if `T` is safe to pass as an argument to `withScratch`.
pub fn isSafeScratchArg(comptime T: type) bool {
    return comptime safeScratchArgDiagnostic(T) == null;
}

/// Rule 5b: Runs `workFn(arena_allocator, args...)` inside a temporary arena
/// that is freed immediately on return, statically guaranteeing no pointer
/// escapes via the return value or mutable out-parameters.
pub fn withScratch(
    backing: std.mem.Allocator,
    comptime workFn: anytype,
    args: anytype,
) fnReturnType(@TypeOf(workFn)) {
    comptime {
        assertNoEscapeReturn(@TypeOf(workFn));
        if (safeScratchArgDiagnostic(@TypeOf(args))) |msg| {
            @compileError("z-runtime safety [Rule 5 - SafeScratchArgs] failed: " ++ msg);
        }
    }
    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    return @call(.auto, workFn, .{arena.allocator()} ++ args);
}

// ============================================================================
// Rule 6: Comptime OS Backend Contract & No-C-Pointer-Leak Verification
// ============================================================================

fn containsCPointerDepth(comptime T: type, comptime depth: usize) bool {
    if (depth == 0) return false;
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .c or containsCPointerDepth(p.child, depth - 1),
        .optional => |opt| containsCPointerDepth(opt.child, depth - 1),
        .error_union => |eu| containsCPointerDepth(eu.payload, depth - 1),
        .array => |arr| containsCPointerDepth(arr.child, depth - 1),
        .vector => |vec| containsCPointerDepth(vec.child, depth - 1),
        .@"fn" => |fn_info| {
            if (fn_info.return_type) |ret_t| {
                if (containsCPointerDepth(ret_t, depth - 1)) return true;
            }
            inline for (fn_info.param_types) |param_type| {
                if (param_type) |param_t| {
                    if (containsCPointerDepth(param_t, depth - 1)) return true;
                }
            }
            return false;
        },
        .@"struct" => |st| {
            inline for (st.field_types) |field_type| {
                if (containsCPointerDepth(field_type, depth - 1)) return true;
            }
            return false;
        },
        .@"union" => |un| {
            inline for (un.field_types) |field_type| {
                if (containsCPointerDepth(field_type, depth - 1)) return true;
            }
            return false;
        },
        else => false,
    };
}

fn containsCPointer(comptime T: type) bool {
    return containsCPointerDepth(T, 16);
}

/// Returns `true` at comptime if `T` directly or transitively contains a raw C pointer (`[*c]T`).
pub fn hasCPointer(comptime T: type) bool {
    return comptime containsCPointer(T);
}

/// Rule 6: Enforces at compile time that an OS backend module `Impl` exports
/// every declaration listed in `required_decls` AND that none of those public
/// functions leak raw C pointers (`[*c]T`) in their parameter or return types.
pub fn verifyBackend(
    comptime module_name: []const u8,
    comptime Impl: type,
    comptime required_decls: []const []const u8,
) void {
    comptime {
        @setEvalBranchQuota(50_000);
        for (required_decls) |decl_name| {
            if (!@hasDecl(Impl, decl_name)) {
                @compileError(std.fmt.comptimePrint(
                    "z-runtime safety [Rule 6 - BackendContract] failed: OS backend for '{s}' is missing required declaration '{s}'",
                    .{ module_name, decl_name },
                ));
            }
            const field_val = @field(Impl, decl_name);
            const FieldT = @TypeOf(field_val);
            if (@typeInfo(FieldT) == .@"fn") {
                const fn_info = @typeInfo(FieldT).@"fn";
                if (fn_info.return_type) |ret_t| {
                    if (containsCPointer(ret_t)) {
                        @compileError(std.fmt.comptimePrint(
                            "z-runtime safety [Rule 6 - NoCPointerLeak] failed: '{s}.{s}' returns raw C pointer type '{s}'",
                            .{ module_name, decl_name, @typeName(ret_t) },
                        ));
                    }
                }
                for (fn_info.param_types) |param_type| {
                    if (param_type) |param_t| {
                        if (containsCPointer(param_t)) {
                            @compileError(std.fmt.comptimePrint(
                                "z-runtime safety [Rule 6 - NoCPointerLeak] failed: '{s}.{s}' accepts raw C pointer type '{s}'",
                                .{ module_name, decl_name, @typeName(param_t) },
                            ));
                        }
                    }
                }
            }
        }
    }
}

/// Rule 6b: Inspects every public declaration of `Mod` at comptime and verifies
/// that no public function parameter, return type, or exported type leaks a raw
/// C pointer (`[*c]T`).
pub fn verifyModule(comptime module_name: []const u8, comptime Mod: type) void {
    comptime {
        @setEvalBranchQuota(50_000);
        for (@typeInfo(Mod).@"struct".decl_names) |decl_name| {
            const field_val = @field(Mod, decl_name);
            const FieldT = @TypeOf(field_val);
            if (@typeInfo(FieldT) == .@"fn") {
                const fn_info = @typeInfo(FieldT).@"fn";
                if (fn_info.return_type) |ret_t| {
                    if (containsCPointer(ret_t)) {
                        @compileError(std.fmt.comptimePrint(
                            "z-runtime safety [Rule 6 - NoCPointerLeak] failed: '{s}.{s}' returns raw C pointer type '{s}'",
                            .{ module_name, decl_name, @typeName(ret_t) },
                        ));
                    }
                }
                for (fn_info.param_types) |param_type| {
                    if (param_type) |param_t| {
                        if (containsCPointer(param_t)) {
                            @compileError(std.fmt.comptimePrint(
                                "z-runtime safety [Rule 6 - NoCPointerLeak] failed: '{s}.{s}' accepts raw C pointer type '{s}'",
                                .{ module_name, decl_name, @typeName(param_t) },
                            ));
                        }
                    }
                }
            } else if (FieldT == type) {
                if (containsCPointer(field_val)) {
                    @compileError(std.fmt.comptimePrint(
                        "z-runtime safety [Rule 6 - NoCPointerLeak] failed: '{s}.{s}' type contains raw C pointer",
                        .{ module_name, decl_name },
                    ));
                }
            }
        }
    }
}

// ============================================================================
// Rule 7: Page Alignment & Size Guards
// ============================================================================

/// Rule 7: Verifies at comptime that a pointer type has at least 4096-byte
/// alignment for virtual memory protection (`mprotect` / `VirtualProtect`).
pub fn assertPageAlignedPtr(comptime PtrT: type) void {
    comptime {
        const info = @typeInfo(PtrT);
        if (info != .pointer or (info.pointer.attrs.@"align" orelse @alignOf(info.pointer.child)) < 4096) {
            @compileError("z-runtime safety [Rule 7 - PageAlignedPtr] failed: expected pointer aligned to >= 4096 bytes, got '" ++ @typeName(PtrT) ++ "'");
        }
    }
}

// ============================================================================
// Unit Tests (Comptime + Runtime Verification)
// ============================================================================

test "Rule 1 & 2: pointer-free POD checks" {
    const GoodPod = extern struct {
        a: u64,
        b: i32,
        c: u32,
    };
    comptime {
        assertNoPointers(GoodPod);
        assertPod(GoodPod);
        assertFfiSize(GoodPod, 16);
    }
    try std.testing.expect(!hasPointers(GoodPod));
    try std.testing.expect(isPod(GoodPod));
    try std.testing.expect(hasPointers([]const u8));
    try std.testing.expect(hasPointers(struct { p: ?*u8 }));
    try std.testing.expect(!isPod(struct { x: u32 })); // non-extern struct
}

test "Rule 3: OwnedHandle typestate prevents double-take" {
    const FakeTag = struct {};
    const H = OwnedHandle(FakeTag, i32, -1);

    var h = H.fromRaw(7);
    try std.testing.expect(h.isValid());
    try std.testing.expectEqual(@as(i32, 7), h.raw());
    try std.testing.expectEqual(@as(?i32, 7), h.take());
    try std.testing.expect(!h.isValid());
    try std.testing.expectEqual(@as(?i32, null), h.take());
}

test "Rule 4: BoundedBuf prevents overflow and maintains null terminator" {
    var buf = BoundedBuf(8).init();
    try buf.appendSlice("hello");
    try std.testing.expectEqualStrings("hello", buf.slice());
    try std.testing.expectEqual(@as(u8, 0), buf.sliceZ()[5]);
    try std.testing.expectError(error.BufferOverflow, buf.appendSlice("1234"));
    try buf.appendSlice("123");
    try std.testing.expectEqualStrings("hello123", buf.slice());
}

test "Rule 4b: BoundedBuf.fromCStrSlice rejects empty strings and embedded NULs" {
    const ok = try BoundedBuf(16).fromCStrSlice("safe_path");
    try std.testing.expectEqualStrings("safe_path", ok.slice());
    try std.testing.expectEqual(@as(u8, 0), ok.sliceZ()[9]);

    try std.testing.expectError(error.InvalidInput, BoundedBuf(16).fromCStrSlice(""));
    try std.testing.expectError(error.InvalidInput, BoundedBuf(16).fromCStrSlice("abc\x00def"));
    try std.testing.expectError(error.InvalidInput, BoundedBuf(16).fromCStrSlice("\x00"));
    try std.testing.expectError(error.BufferOverflow, BoundedBuf(4).fromCStrSlice("toolong"));
}

test "Rule 5: withScratch executes safely and blocks nested escape vectors" {
    const Work = struct {
        fn sumLen(alloc: std.mem.Allocator, a: []const u8, b: []const u8) !usize {
            const joined = try std.mem.concat(alloc, u8, &.{ a, b });
            return joined.len;
        }
    };
    const total = try withScratch(std.testing.allocator, Work.sumLen, .{ "zawra", "-rt" });
    try std.testing.expectEqual(@as(usize, 8), total);

    // Safe arguments
    try std.testing.expect(isSafeScratchArg([]const u8));
    try std.testing.expect(isSafeScratchArg(*const u32));
    try std.testing.expect(isSafeScratchArg([4]u32));
    try std.testing.expect(isSafeScratchArg(union(enum) { a: u32, b: []const u8 }));
    try std.testing.expect(isSafeScratchArg(anyerror!u64));

    // Unsafe arguments that previously bypassed Rule 5
    const BoxWithMutOut = struct { out: *[]const u8 };
    const UnionWithMutOut = union(enum) { safe: u32, out: *[]const u8 };
    try std.testing.expect(!isSafeScratchArg(*const BoxWithMutOut));
    try std.testing.expect(!isSafeScratchArg([]const *[]const u8));
    try std.testing.expect(!isSafeScratchArg(*const std.mem.Allocator));
    try std.testing.expect(!isSafeScratchArg([2]*[]const u8));
    try std.testing.expect(!isSafeScratchArg(UnionWithMutOut));
    try std.testing.expect(!isSafeScratchArg(anyerror!*[]const u8));
}

test "Rule 6 & 7: verifyBackend, nested C-pointer detection, and page-alignment checks" {
    const MockBackend = struct {
        pub fn ping(x: u32) u32 {
            return x + 1;
        }
    };
    comptime {
        verifyBackend("mock", MockBackend, &.{"ping"});
        assertPageAlignedPtr([*]align(4096) u8);
    }
    try std.testing.expectEqual(@as(u32, 2), MockBackend.ping(1));

    const StructWithCPtr = struct { raw: [*c]u8 };
    const UnionWithCPtr = union { raw: [*c]const u8, count: usize };
    const SafeStruct = struct { ptr: ?*anyopaque, len: usize };
    const FnPtrWithCParam = *const fn ([*c]u8) callconv(.c) void;
    const FnPtrWithCRet = *const fn (usize) callconv(.c) [*c]const u8;
    const SafeFnPtr = *const fn (?*anyopaque, usize) callconv(.c) void;
    try std.testing.expect(hasCPointer([*c]u8));
    try std.testing.expect(hasCPointer(StructWithCPtr));
    try std.testing.expect(hasCPointer(UnionWithCPtr));
    try std.testing.expect(hasCPointer(?StructWithCPtr));
    try std.testing.expect(hasCPointer(FnPtrWithCParam));
    try std.testing.expect(hasCPointer(FnPtrWithCRet));
    try std.testing.expect(hasCPointer(?FnPtrWithCParam));
    try std.testing.expect(hasCPointer(@Vector(2, [*c]u8)));
    try std.testing.expect(!hasCPointer(SafeStruct));
    try std.testing.expect(!hasCPointer(SafeFnPtr));
    try std.testing.expect(!hasCPointer(@Vector(4, u32)));
}
