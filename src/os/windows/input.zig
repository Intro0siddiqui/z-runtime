//! Windows Win32 VK_* virtual keycode mapping to OS-neutral `types.KeyCode`.

const types = @import("../../types.zig");

/// Maps a Win32 virtual-key code (`VK_*`) into an OS-neutral `types.KeyCode`.
pub fn fromNativeScancode(code: u32) types.KeyCode {
    return switch (code) {
        // Control / navigation
        0x1B => .escape, // VK_ESCAPE
        0x0D => .enter, // VK_RETURN
        0x09 => .tab, // VK_TAB
        0x08 => .backspace, // VK_BACK
        0x20 => .space, // VK_SPACE
        0x2E => .delete, // VK_DELETE
        0x2D => .insert, // VK_INSERT
        0x24 => .home, // VK_HOME
        0x23 => .end, // VK_END
        0x21 => .page_up, // VK_PRIOR
        0x22 => .page_down, // VK_NEXT
        0x25 => .arrow_left, // VK_LEFT
        0x27 => .arrow_right, // VK_RIGHT
        0x26 => .arrow_up, // VK_UP
        0x28 => .arrow_down, // VK_DOWN

        // Modifiers (generic VK_SHIFT/CONTROL/MENU map to left_* as well)
        0x10, 0xA0 => .left_shift, // VK_SHIFT, VK_LSHIFT
        0xA1 => .right_shift, // VK_RSHIFT
        0x11, 0xA2 => .left_ctrl, // VK_CONTROL, VK_LCONTROL
        0xA3 => .right_ctrl, // VK_RCONTROL
        0x12, 0xA4 => .left_alt, // VK_MENU, VK_LMENU
        0xA5 => .right_alt, // VK_RMENU
        0x5B => .left_super, // VK_LWIN
        0x5C => .right_super, // VK_RWIN

        // Digits '0'..'9'
        '0' => .digit_0,
        '1' => .digit_1,
        '2' => .digit_2,
        '3' => .digit_3,
        '4' => .digit_4,
        '5' => .digit_5,
        '6' => .digit_6,
        '7' => .digit_7,
        '8' => .digit_8,
        '9' => .digit_9,

        // Letters 'A'..'Z'
        'A' => .a,
        'B' => .b,
        'C' => .c,
        'D' => .d,
        'E' => .e,
        'F' => .f,
        'G' => .g,
        'H' => .h,
        'I' => .i,
        'J' => .j,
        'K' => .k,
        'L' => .l,
        'M' => .m,
        'N' => .n,
        'O' => .o,
        'P' => .p,
        'Q' => .q,
        'R' => .r,
        'S' => .s,
        'T' => .t,
        'U' => .u,
        'V' => .v,
        'W' => .w,
        'X' => .x,
        'Y' => .y,
        'Z' => .z,

        // Function keys VK_F1..VK_F12
        0x70 => .f1,
        0x71 => .f2,
        0x72 => .f3,
        0x73 => .f4,
        0x74 => .f5,
        0x75 => .f6,
        0x76 => .f7,
        0x77 => .f8,
        0x78 => .f9,
        0x79 => .f10,
        0x7A => .f11,
        0x7B => .f12,

        // OEM punctuation (US layout)
        0xBD => .minus, // VK_OEM_MINUS
        0xBB => .equal, // VK_OEM_PLUS
        0xDB => .left_bracket, // VK_OEM_4
        0xDD => .right_bracket, // VK_OEM_6
        0xDC => .backslash, // VK_OEM_5
        0xBA => .semicolon, // VK_OEM_1
        0xDE => .apostrophe, // VK_OEM_7
        0xC0 => .grave, // VK_OEM_3
        0xBC => .comma, // VK_OEM_COMMA
        0xBE => .period, // VK_OEM_PERIOD
        0xBF => .slash, // VK_OEM_2

        else => .unknown,
    };
}
