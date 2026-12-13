//! Linux evdev `KEY_*` scancode to OS-neutral `KeyCode` mapping backend.

const types = @import("../../types.zig");

/// Maps a Linux evdev `KEY_*` code (`<linux/input-event-codes.h>`) to `types.KeyCode`.
pub fn fromNativeScancode(code: u32) types.KeyCode {
    return switch (code) {
        // Row 1: Escape, digits, punctuation, Backspace
        1 => .escape,
        2 => .digit_1,
        3 => .digit_2,
        4 => .digit_3,
        5 => .digit_4,
        6 => .digit_5,
        7 => .digit_6,
        8 => .digit_7,
        9 => .digit_8,
        10 => .digit_9,
        11 => .digit_0,
        12 => .minus,
        13 => .equal,
        14 => .backspace,

        // Row 2: Tab, Q-P, brackets, Enter
        15 => .tab,
        16 => .q,
        17 => .w,
        18 => .e,
        19 => .r,
        20 => .t,
        21 => .y,
        22 => .u,
        23 => .i,
        24 => .o,
        25 => .p,
        26 => .left_bracket,
        27 => .right_bracket,
        28 => .enter,

        // Row 3: Left Ctrl, A-L, semicolon, apostrophe, grave
        29 => .left_ctrl,
        30 => .a,
        31 => .s,
        32 => .d,
        33 => .f,
        34 => .g,
        35 => .h,
        36 => .j,
        37 => .k,
        38 => .l,
        39 => .semicolon,
        40 => .apostrophe,
        41 => .grave,

        // Row 4: Left Shift, backslash, Z-M, comma, period, slash, Right Shift
        42 => .left_shift,
        43 => .backslash,
        44 => .z,
        45 => .x,
        46 => .c,
        47 => .v,
        48 => .b,
        49 => .n,
        50 => .m,
        51 => .comma,
        52 => .period,
        53 => .slash,
        54 => .right_shift,

        // Modifiers & Space
        56 => .left_alt,
        57 => .space,

        // Function keys F1-F12
        59 => .f1,
        60 => .f2,
        61 => .f3,
        62 => .f4,
        63 => .f5,
        64 => .f6,
        65 => .f7,
        66 => .f8,
        67 => .f9,
        68 => .f10,
        87 => .f11,
        88 => .f12,

        // Right modifiers
        97 => .right_ctrl,
        100 => .right_alt,

        // Navigation & Arrow keys
        102 => .home,
        103 => .arrow_up,
        104 => .page_up,
        105 => .arrow_left,
        106 => .arrow_right,
        107 => .end,
        108 => .arrow_down,
        109 => .page_down,
        110 => .insert,
        111 => .delete,

        // Super / Meta keys
        125 => .left_super,
        126 => .right_super,

        else => .unknown,
    };
}
