//! macOS/Darwin Carbon `kVK_*` virtual keycode mapping.

const types = @import("../../types.zig");

/// Maps a macOS Carbon virtual keycode (`HIToolbox/Events.h` `kVK_*`) to `types.KeyCode`.
pub fn fromNativeScancode(code: u32) types.KeyCode {
    return switch (code) {
        // Letters
        0x00 => .a, // kVK_ANSI_A
        0x0B => .b, // kVK_ANSI_B
        0x08 => .c, // kVK_ANSI_C
        0x02 => .d, // kVK_ANSI_D
        0x0E => .e, // kVK_ANSI_E
        0x03 => .f, // kVK_ANSI_F
        0x05 => .g, // kVK_ANSI_G
        0x04 => .h, // kVK_ANSI_H
        0x22 => .i, // kVK_ANSI_I
        0x26 => .j, // kVK_ANSI_J
        0x28 => .k, // kVK_ANSI_K
        0x25 => .l, // kVK_ANSI_L
        0x2E => .m, // kVK_ANSI_M
        0x2D => .n, // kVK_ANSI_N
        0x1F => .o, // kVK_ANSI_O
        0x23 => .p, // kVK_ANSI_P
        0x0C => .q, // kVK_ANSI_Q
        0x0F => .r, // kVK_ANSI_R
        0x01 => .s, // kVK_ANSI_S
        0x11 => .t, // kVK_ANSI_T
        0x20 => .u, // kVK_ANSI_U
        0x09 => .v, // kVK_ANSI_V
        0x0D => .w, // kVK_ANSI_W
        0x07 => .x, // kVK_ANSI_X
        0x10 => .y, // kVK_ANSI_Y
        0x06 => .z, // kVK_ANSI_Z

        // Digits
        0x1D => .digit_0, // kVK_ANSI_0
        0x12 => .digit_1, // kVK_ANSI_1
        0x13 => .digit_2, // kVK_ANSI_2
        0x14 => .digit_3, // kVK_ANSI_3
        0x15 => .digit_4, // kVK_ANSI_4
        0x17 => .digit_5, // kVK_ANSI_5
        0x16 => .digit_6, // kVK_ANSI_6
        0x1A => .digit_7, // kVK_ANSI_7
        0x1C => .digit_8, // kVK_ANSI_8
        0x19 => .digit_9, // kVK_ANSI_9

        // Punctuation
        0x1B => .minus, // kVK_ANSI_Minus
        0x18 => .equal, // kVK_ANSI_Equal
        0x21 => .left_bracket, // kVK_ANSI_LeftBracket
        0x1E => .right_bracket, // kVK_ANSI_RightBracket
        0x2A => .backslash, // kVK_ANSI_Backslash
        0x29 => .semicolon, // kVK_ANSI_Semicolon
        0x27 => .apostrophe, // kVK_ANSI_Quote
        0x32 => .grave, // kVK_ANSI_Grave
        0x2B => .comma, // kVK_ANSI_Comma
        0x2F => .period, // kVK_ANSI_Period
        0x2C => .slash, // kVK_ANSI_Slash

        // Control / navigation
        0x35 => .escape, // kVK_Escape
        0x24, 0x4C => .enter, // kVK_Return, kVK_ANSI_KeypadEnter
        0x30 => .tab, // kVK_Tab
        0x33 => .backspace, // kVK_Delete (Backspace)
        0x31 => .space, // kVK_Space
        0x75 => .delete, // kVK_ForwardDelete
        0x72 => .insert, // kVK_Help (Insert on Mac keyboards)
        0x73 => .home, // kVK_Home
        0x77 => .end, // kVK_End
        0x74 => .page_up, // kVK_PageUp
        0x79 => .page_down, // kVK_PageDown
        0x7B => .arrow_left, // kVK_LeftArrow
        0x7C => .arrow_right, // kVK_RightArrow
        0x7D => .arrow_down, // kVK_DownArrow
        0x7E => .arrow_up, // kVK_UpArrow

        // Modifiers
        0x38 => .left_shift, // kVK_Shift
        0x3C => .right_shift, // kVK_RightShift
        0x3B => .left_ctrl, // kVK_Control
        0x3E => .right_ctrl, // kVK_RightControl
        0x3A => .left_alt, // kVK_Option
        0x3D => .right_alt, // kVK_RightOption
        0x37 => .left_super, // kVK_Command
        0x36 => .right_super, // kVK_RightCommand

        // Function keys
        0x7A => .f1, // kVK_F1
        0x78 => .f2, // kVK_F2
        0x63 => .f3, // kVK_F3
        0x76 => .f4, // kVK_F4
        0x60 => .f5, // kVK_F5
        0x61 => .f6, // kVK_F6
        0x62 => .f7, // kVK_F7
        0x64 => .f8, // kVK_F8
        0x65 => .f9, // kVK_F9
        0x6D => .f10, // kVK_F10
        0x67 => .f11, // kVK_F11
        0x6F => .f12, // kVK_F12

        else => .unknown,
    };
}
