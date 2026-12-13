//! Sega 32X VDP: dual 128 KB framebuffers, 256-entry CRAM, hardware auto-fill,
//! and per-scanline compositing with the Genesis VDP.

const std = @import("std");

pub const S32xVdp = struct {
    fb: [2][65536]u16 = @splat(@splat(0)),
    cram: [256]u16 = @splat(0),

    bitmap_mode: u2 = 0,
    priority: bool = false,
    lines_240: bool = false,
    screen_shift: bool = false,

    auto_fill_length: u8 = 0,
    auto_fill_start_addr: u16 = 0,
    auto_fill_data: u16 = 0,

    front_fb: u1 = 0,
    requested_fb: u1 = 0,

    in_vblank: bool = false,
    in_hblank: bool = false,
    pal_mode: bool = false,

    hen_bit: bool = false,
    h_interrupt_interval: u8 = 0,
    h_interrupt_counter: u8 = 0,
    frame_swap_count: u32 = 0,

    pub fn reset(self: *S32xVdp, pal_mode: bool) void {
        self.* = .{ .pal_mode = pal_mode };
    }

    inline fn backFbIndex(self: *const S32xVdp) u1 {
        return 1 - self.front_fb;
    }

    pub fn readRegister(self: *const S32xVdp, offset: u32) u16 {
        return switch (offset & 0x0E) {
            0x00 => (@as(u16, @intFromBool(!self.pal_mode)) << 15) |
                (@as(u16, @intFromBool(self.priority)) << 7) |
                (@as(u16, @intFromBool(self.lines_240)) << 6) |
                self.bitmap_mode,
            0x02 => @intFromBool(self.screen_shift),
            0x04 => self.auto_fill_length,
            0x06 => self.auto_fill_start_addr,
            0x08 => self.auto_fill_data,
            0x0A => (@as(u16, @intFromBool(self.in_vblank or self.bitmap_mode == 0)) << 15) |
                (@as(u16, @intFromBool(self.in_hblank)) << 14) |
                (@as(u16, @intFromBool(self.in_vblank or self.in_hblank or self.bitmap_mode == 0)) << 13) |
                self.front_fb,
            else => 0,
        };
    }

    pub fn writeRegister(self: *S32xVdp, offset: u32, value: u16) void {
        switch (offset & 0x0E) {
            0x00 => {
                self.priority = (value & 0x80) != 0;
                self.lines_240 = (value & 0x40) != 0;
                self.bitmap_mode = @truncate(value);
                if (self.bitmap_mode == 0 and self.front_fb != self.requested_fb) {
                    self.front_fb = self.requested_fb;
                    self.frame_swap_count += 1;
                }
            },
            0x02 => self.screen_shift = (value & 0x01) != 0,
            0x04 => self.auto_fill_length = @truncate(value),
            0x06 => self.auto_fill_start_addr = value,
            0x08 => {
                self.auto_fill_data = value;
                const back = &self.fb[self.backFbIndex()];
                const count: usize = @as(usize, self.auto_fill_length) + 1;
                for (0..count) |_| {
                    back[self.auto_fill_start_addr] = value;
                    self.auto_fill_start_addr = (self.auto_fill_start_addr & 0xFF00) |
                        ((self.auto_fill_start_addr +% 1) & 0x00FF);
                }
            },
            0x0A => {
                self.requested_fb = @truncate(value & 0x01);
                if ((self.in_vblank or self.bitmap_mode == 0) and self.front_fb != self.requested_fb) {
                    self.front_fb = self.requested_fb;
                    self.frame_swap_count += 1;
                }
            },
            else => {},
        }
    }

    pub fn readFb16(self: *const S32xVdp, word_addr: u16) u16 {
        return self.fb[self.backFbIndex()][word_addr];
    }

    pub fn readFb8(self: *const S32xVdp, byte_addr: u32) u8 {
        const word = self.fb[self.backFbIndex()][@intCast((byte_addr >> 1) & 0xFFFF)];
        return if ((byte_addr & 1) == 0) @truncate(word >> 8) else @truncate(word);
    }

    pub fn writeFb8(self: *S32xVdp, byte_addr: u32, value: u8) void {
        // 32X hardware ignores 8-bit framebuffer writes of 0x00.
        if (value == 0) return;
        const idx: usize = @intCast((byte_addr >> 1) & 0xFFFF);
        const back = &self.fb[self.backFbIndex()];
        if ((byte_addr & 1) == 0) {
            back[idx] = (back[idx] & 0x00FF) | (@as(u16, value) << 8);
        } else {
            back[idx] = (back[idx] & 0xFF00) | value;
        }
    }

    pub fn writeFb16(self: *S32xVdp, word_addr: u16, value: u16, overwrite: bool) void {
        const back = &self.fb[self.backFbIndex()];
        if (!overwrite) {
            back[word_addr] = value;
            return;
        }
        var cur = back[word_addr];
        if ((value & 0xFF00) != 0) cur = (cur & 0x00FF) | (value & 0xFF00);
        if ((value & 0x00FF) != 0) cur = (cur & 0xFF00) | (value & 0x00FF);
        back[word_addr] = cur;
    }

    pub fn readCram16(self: *const S32xVdp, offset: u32) u16 {
        return self.cram[@intCast((offset >> 1) & 0xFF)];
    }

    pub fn writeCram16(self: *S32xVdp, offset: u32, value: u16) void {
        self.cram[@intCast((offset >> 1) & 0xFF)] = value;
    }

    pub fn readCram8(self: *const S32xVdp, offset: u32) u8 {
        const word = self.readCram16(offset);
        return if ((offset & 1) == 0) @truncate(word >> 8) else @truncate(word);
    }

    pub fn writeCram8(self: *S32xVdp, offset: u32, value: u8) void {
        const idx: usize = @intCast((offset >> 1) & 0xFF);
        if ((offset & 1) == 0) {
            self.cram[idx] = (self.cram[idx] & 0x00FF) | (@as(u16, value) << 8);
        } else {
            self.cram[idx] = (self.cram[idx] & 0xFF00) | value;
        }
    }

    pub fn notifyVBlankStart(self: *S32xVdp) void {
        self.in_vblank = true;
        if (self.front_fb != self.requested_fb) {
            self.front_fb = self.requested_fb;
            self.frame_swap_count += 1;
        }
    }

    pub fn notifyVBlankEnd(self: *S32xVdp) void {
        self.in_vblank = false;
        self.h_interrupt_counter = self.h_interrupt_interval;
    }

    pub fn notifyHBlankStart(self: *S32xVdp, line: u16, visible_lines: u16) bool {
        self.in_hblank = true;
        if (line < visible_lines or self.hen_bit) {
            if (self.h_interrupt_counter == 0) {
                self.h_interrupt_counter = self.h_interrupt_interval;
                return true;
            }
            self.h_interrupt_counter -= 1;
        }
        return false;
    }

    pub fn notifyHBlankEnd(self: *S32xVdp) void {
        self.in_hblank = false;
    }

    inline fn readFrontFbByte(front: *const [65536]u16, byte_addr: u32) u8 {
        const word = front[@intCast((byte_addr >> 1) & 0xFFFF)];
        return if ((byte_addr & 1) == 0) @truncate(word >> 8) else @truncate(word);
    }

    inline fn rgb555ToArgb8888(word: u16) u32 {
        const r5: u32 = word & 0x1F;
        const g5: u32 = (word >> 5) & 0x1F;
        const b5: u32 = (word >> 10) & 0x1F;
        const r8 = (r5 << 3) | (r5 >> 2);
        const g8 = (g5 << 3) | (g5 >> 2);
        const b8 = (b5 << 3) | (b5 >> 2);
        return 0xFF00_0000 | (r8 << 16) | (g8 << 8) | b8;
    }

    pub fn compositeScanline(
        self: *const S32xVdp,
        line: u16,
        gen_pixels: []u32,
        gen_is_backdrop: []const bool,
        screen_width: u16,
    ) void {
        if (self.bitmap_mode == 0 or line >= 240) return;

        const front = &self.fb[self.front_fb];
        const line_word = front[line];
        var line_buf: [320]u16 = @splat(0);

        switch (self.bitmap_mode) {
            0 => unreachable,
            1 => {
                // Packed pixel: 1 byte per pixel -> CRAM lookup.
                var byte_addr: u32 = (@as(u32, line_word) * 2 + @intFromBool(self.screen_shift)) & 0x1FFFF;
                for (&line_buf) |*dst| {
                    const idx = readFrontFbByte(front, byte_addr);
                    dst.* = self.cram[idx];
                    byte_addr = (byte_addr + 1) & 0x1FFFF;
                }
            },
            2 => {
                // Direct color: 1 word per pixel.
                var word_addr = line_word;
                for (&line_buf) |*dst| {
                    dst.* = front[word_addr];
                    word_addr +%= 1;
                }
            },
            3 => {
                // Run-length: high byte = (count - 1), low byte = CRAM index.
                var word_addr = line_word;
                var x: usize = 0;
                while (x < 320) {
                    const w = front[word_addr];
                    word_addr +%= 1;
                    const count: usize = @as(usize, w >> 8) + 1;
                    const color = self.cram[w & 0xFF];
                    const end = @min(320, x + count);
                    while (x < end) : (x += 1) {
                        line_buf[x] = color;
                    }
                }
            },
        }

        const limit = @min(@as(usize, screen_width), 320);
        for (0..limit) |x| {
            const s32x_word = line_buf[x];
            const through = (s32x_word & 0x8000) != 0;
            const show_s32x = (self.priority != through) or gen_is_backdrop[x];
            if (show_s32x) {
                gen_pixels[x] = rgb555ToArgb8888(s32x_word);
            }
        }
    }
};

test "32x vdp auto-fill wraps low 8 bits of start address" {
    const t = std.testing;
    var vdp = S32xVdp{};

    vdp.writeRegister(0x04, 3); // length = 4 words
    vdp.writeRegister(0x06, 0x01FE);
    vdp.writeRegister(0x08, 0xABCD); // triggers fill

    // Low byte wraps 0xFE -> 0xFF -> 0x00 -> 0x01, keeping high byte 0x01.
    try t.expectEqual(@as(u16, 0xABCD), vdp.readFb16(0x01FE));
    try t.expectEqual(@as(u16, 0xABCD), vdp.readFb16(0x01FF));
    try t.expectEqual(@as(u16, 0xABCD), vdp.readFb16(0x0100));
    try t.expectEqual(@as(u16, 0xABCD), vdp.readFb16(0x0101));
    try t.expectEqual(@as(u16, 0x0102), vdp.auto_fill_start_addr);
}

test "32x vdp byte writes ignore zero and overwrite skips zero bytes" {
    const t = std.testing;
    var vdp = S32xVdp{};

    vdp.writeFb16(0x0010, 0x1234, false);
    vdp.writeFb8(0x0020, 0x00); // ignored
    vdp.writeFb8(0x0021, 0x56);
    try t.expectEqual(@as(u16, 0x1256), vdp.readFb16(0x0010));

    vdp.writeFb16(0x0010, 0x7800, true); // high byte written, low byte skipped
    try t.expectEqual(@as(u16, 0x7856), vdp.readFb16(0x0010));

    vdp.writeFb16(0x0010, 0x0000, false); // non-overwrite writes zero
    try t.expectEqual(@as(u16, 0x0000), vdp.readFb16(0x0010));
}

test "32x vdp vblank swap, rendering modes, and priority compositing" {
    const t = std.testing;
    var vdp = S32xVdp{};
    vdp.writeRegister(0x00, 0x01); // Packed pixel, PRI=0
    vdp.writeCram16(2, 0x001F); // CRAM[1] = pure red (T=0)
    vdp.writeCram16(4, 0x83E0); // CRAM[2] = pure green (T=1)

    // Back buffer is 1 initially; write line table at word 0 -> word 0x100 (byte 0x200).
    vdp.writeFb16(0, 0x0100, false);
    vdp.writeFb8(0x200, 1);
    vdp.writeFb8(0x201, 2);

    // Request swap to FB 1 during active display: deferred until VBlank.
    vdp.writeRegister(0x0A, 1);
    try t.expectEqual(@as(u1, 0), vdp.front_fb);
    vdp.notifyVBlankStart();
    try t.expectEqual(@as(u1, 1), vdp.front_fb);
    try t.expectEqual(@as(u32, 1), vdp.frame_swap_count);

    var pixels: [320]u32 = @splat(0xFF11_2233);
    var backdrop: [320]bool = @splat(false);
    backdrop[0] = true; // x=0 is backdrop, x=1 is active Genesis tile

    // PRI=0:
    // - x=0: T=0 -> PRI!=T is false, but backdrop=true => shows 32X red (0xFFFF0000)
    // - x=1: T=1 -> PRI!=T is true => shows 32X green (0xFF00FF00)
    vdp.compositeScanline(0, &pixels, &backdrop, 320);
    try t.expectEqual(@as(u32, 0xFFFF_0000), pixels[0]);
    try t.expectEqual(@as(u32, 0xFF00_FF00), pixels[1]);
}
