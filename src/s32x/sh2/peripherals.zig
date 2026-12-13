//! SH7604 on-chip peripherals: DIVU, FRT, WDT, DMAC, INTC, UBC, SCI, and BSC.

const std = @import("std");

pub const Divu = struct {
    dvsr: i32 = 0,
    dvcr: u32 = 0,
    vcrdiv: u16 = 0,
    dvdnth: i32 = 0,
    dvdntl: u32 = 0,
    dvdntuh: i32 = 0,
    dvdntul: u32 = 0,

    pub fn reset(self: *Divu) void {
        self.* = .{};
    }

    pub fn interruptPending(self: *const Divu) bool {
        return (self.dvcr & 0x03) == 0x03;
    }

    fn executeDivision(self: *Divu, dividend: i64) void {
        if (self.dvsr == 0) {
            self.dvcr |= 1;
            self.dvdntl = if (dividend >= 0) 0x7FFF_FFFF else 0x8000_0000;
            self.dvdntuh = self.dvdnth;
            self.dvdntul = self.dvdntl;
            return;
        }

        if (dividend == std.math.minInt(i64) and self.dvsr == -1) {
            self.dvcr |= 1;
            self.dvdntl = 0x8000_0000;
            self.dvdnth = 0;
            self.dvdntuh = self.dvdnth;
            self.dvdntul = self.dvdntl;
            return;
        }

        const divisor: i64 = self.dvsr;
        const q = @divTrunc(dividend, divisor);
        const r = @rem(dividend, divisor);

        if (q > std.math.maxInt(i32)) {
            self.dvcr |= 1;
            self.dvdntl = 0x7FFF_FFFF;
            self.dvdnth = @truncate(r);
        } else if (q < std.math.minInt(i32)) {
            self.dvcr |= 1;
            self.dvdntl = 0x8000_0000;
            self.dvdnth = @truncate(r);
        } else {
            self.dvdntl = @bitCast(@as(i32, @intCast(q)));
            self.dvdnth = @intCast(r);
        }
        self.dvdntuh = self.dvdnth;
        self.dvdntul = self.dvdntl;
    }

    pub fn read32(self: *const Divu, offset: u32) u32 {
        return switch (offset & 0x1C) {
            0x00 => @bitCast(self.dvsr),
            0x04 => self.dvdntl,
            0x08 => self.dvcr,
            0x0C => self.vcrdiv,
            0x10 => @bitCast(self.dvdnth),
            0x14 => self.dvdntl,
            0x18 => @bitCast(self.dvdntuh),
            0x1C => self.dvdntul,
            else => unreachable,
        };
    }

    pub fn read16(self: *const Divu, offset: u32) u16 {
        const val = self.read32(offset);
        return if ((offset & 2) == 0) @truncate(val >> 16) else @truncate(val);
    }

    pub fn write32(self: *Divu, offset: u32, value: u32) void {
        switch (offset & 0x1C) {
            0x00 => self.dvsr = @bitCast(value),
            0x04 => {
                const signed_val: i32 = @bitCast(value);
                self.executeDivision(@as(i64, signed_val));
            },
            0x08 => {
                // OVF (bit 0) can only be cleared by writing 0; OVFIE (bit 1) is R/W.
                self.dvcr = (self.dvcr & (value & 1)) | (value & 2);
            },
            0x0C => self.vcrdiv = @truncate(value),
            0x10 => self.dvdnth = @bitCast(value),
            0x14 => {
                self.dvdntl = value;
                const dividend: i64 = (@as(i64, self.dvdnth) << 32) | @as(i64, self.dvdntl);
                self.executeDivision(dividend);
            },
            0x18 => self.dvdntuh = @bitCast(value),
            0x1C => self.dvdntul = value,
            else => unreachable,
        }
    }

    pub fn write16(self: *Divu, offset: u32, value: u16) void {
        if ((offset & 0x1C) == 0x08) {
            self.write32(0x08, value);
            return;
        }
        if ((offset & 0x1C) == 0x0C) {
            self.vcrdiv = value;
            return;
        }
        const cur = self.read32(offset);
        const merged = if ((offset & 2) == 0)
            (cur & 0x0000_FFFF) | (@as(u32, value) << 16)
        else
            (cur & 0xFFFF_0000) | @as(u32, value);
        self.write32(offset, merged);
    }
};

pub const Frt = struct {
    tier: u8 = 0x01,
    ftcsr: u8 = 0,
    ftcsr_read_flags: u8 = 0,
    frc: u16 = 0,
    ocra: u16 = 0xFFFF,
    ocrb: u16 = 0xFFFF,
    tcr: u8 = 0,
    tocr: u8 = 0xE0,
    icr: u16 = 0,
    prescaler: u32 = 0,

    pub fn reset(self: *Frt) void {
        self.* = .{};
    }

    pub fn tick(self: *Frt, cycles: u32) void {
        const divider: u32 = switch (self.tcr & 0x03) {
            0 => 8,
            1 => 32,
            2 => 128,
            3 => return,
            else => unreachable,
        };
        self.prescaler += cycles;
        while (self.prescaler >= divider) {
            self.prescaler -= divider;
            if (self.frc == self.ocra) {
                self.ftcsr |= 0x08;
                if ((self.ftcsr & 0x01) != 0) {
                    self.frc = 0;
                }
            }
            if (self.frc == self.ocrb) {
                self.ftcsr |= 0x04;
            }
            const next = self.frc +% 1;
            if (next == 0) {
                self.ftcsr |= 0x02;
            }
            self.frc = next;
        }
    }

    pub fn iciPending(self: *const Frt) bool {
        return (self.tier & 0x80) != 0 and (self.ftcsr & 0x80) != 0;
    }

    pub fn ociPending(self: *const Frt) bool {
        return ((self.tier & 0x08) != 0 and (self.ftcsr & 0x08) != 0) or
            ((self.tier & 0x04) != 0 and (self.ftcsr & 0x04) != 0);
    }

    pub fn oviPending(self: *const Frt) bool {
        return (self.tier & 0x02) != 0 and (self.ftcsr & 0x02) != 0;
    }

    pub fn read8(self: *Frt, addr: u32) u8 {
        return switch (addr) {
            0xFFFF_FE10 => self.tier | 0x01,
            0xFFFF_FE11 => {
                self.ftcsr_read_flags |= (self.ftcsr & 0x8E);
                return self.ftcsr;
            },
            0xFFFF_FE12 => @truncate(self.frc >> 8),
            0xFFFF_FE13 => @truncate(self.frc),
            0xFFFF_FE14 => {
                const ocr = if ((self.tocr & 0x10) != 0) self.ocrb else self.ocra;
                return @truncate(ocr >> 8);
            },
            0xFFFF_FE15 => {
                const ocr = if ((self.tocr & 0x10) != 0) self.ocrb else self.ocra;
                return @truncate(ocr);
            },
            0xFFFF_FE16 => self.tcr,
            0xFFFF_FE17 => self.tocr | 0xE0,
            0xFFFF_FE18 => @truncate(self.icr >> 8),
            0xFFFF_FE19 => @truncate(self.icr),
            else => 0,
        };
    }

    pub fn write8(self: *Frt, addr: u32, value: u8) void {
        switch (addr) {
            0xFFFF_FE10 => self.tier = value | 0x01,
            0xFFFF_FE11 => {
                const clear_mask = (~value) & self.ftcsr_read_flags & 0x8E;
                self.ftcsr = (self.ftcsr & ~clear_mask & 0x8E) | (value & 0x01);
                self.ftcsr_read_flags &= ~clear_mask;
            },
            0xFFFF_FE12 => self.frc = (self.frc & 0x00FF) | (@as(u16, value) << 8),
            0xFFFF_FE13 => self.frc = (self.frc & 0xFF00) | @as(u16, value),
            0xFFFF_FE14 => {
                if ((self.tocr & 0x10) != 0) {
                    self.ocrb = (self.ocrb & 0x00FF) | (@as(u16, value) << 8);
                } else {
                    self.ocra = (self.ocra & 0x00FF) | (@as(u16, value) << 8);
                }
            },
            0xFFFF_FE15 => {
                if ((self.tocr & 0x10) != 0) {
                    self.ocrb = (self.ocrb & 0xFF00) | @as(u16, value);
                } else {
                    self.ocra = (self.ocra & 0xFF00) | @as(u16, value);
                }
            },
            0xFFFF_FE16 => self.tcr = value,
            0xFFFF_FE17 => self.tocr = value | 0xE0,
            else => {},
        }
    }
};

pub const Wdt = struct {
    wtcsr: u8 = 0,
    wtcnt: u8 = 0,
    rstcsr: u8 = 0,
    prescaler: u32 = 0,

    const dividers = [_]u32{ 2, 64, 128, 256, 512, 1024, 2048, 4096 };

    pub fn reset(self: *Wdt) void {
        self.* = .{};
    }

    pub fn tick(self: *Wdt, cycles: u32) void {
        if ((self.wtcsr & 0x20) == 0) {
            self.wtcnt = 0;
            self.prescaler = 0;
            return;
        }
        const div = dividers[self.wtcsr & 0x07];
        self.prescaler += cycles;
        while (self.prescaler >= div) {
            self.prescaler -= div;
            const next = self.wtcnt +% 1;
            self.wtcnt = next;
            if (next == 0) {
                if ((self.wtcsr & 0x40) != 0) {
                    self.rstcsr |= 0x80;
                } else {
                    self.wtcsr |= 0x80;
                }
            }
        }
    }

    pub fn interruptPending(self: *const Wdt) bool {
        return (self.wtcsr & 0xC0) == 0x80;
    }

    pub fn read8(self: *const Wdt, addr: u32) u8 {
        return switch (addr) {
            0xFFFF_FE80 => self.wtcsr | 0x18,
            0xFFFF_FE81 => self.wtcnt,
            0xFFFF_FE82, 0xFFFF_FE83 => self.rstcsr | 0x1F,
            else => 0,
        };
    }

    pub fn write16(self: *Wdt, addr: u32, value: u16) void {
        const hi: u8 = @truncate(value >> 8);
        const lo: u8 = @truncate(value);
        switch (addr & 0x02) {
            0x00 => {
                if (hi == 0xA5) {
                    // Bit 7 (OVF) can only be cleared by writing 0.
                    self.wtcsr = (self.wtcsr & (lo & 0x80)) | (lo & 0x7F);
                } else if (hi == 0x5A) {
                    self.wtcnt = lo;
                }
            },
            0x02 => {
                if (hi == 0xA5) {
                    if ((lo & 0x80) == 0) {
                        self.rstcsr &= 0x7F;
                    }
                } else if (hi == 0x5A) {
                    self.rstcsr = (self.rstcsr & 0x9F) | (lo & 0x60);
                }
            },
            else => unreachable,
        }
    }
};

pub const Dmac = struct {
    pub const Channel = struct {
        sar: u32 = 0,
        dar: u32 = 0,
        tcr: u32 = 0,
        chcr: u32 = 0,
        vcrdma: u8 = 0,
        drcr: u8 = 0,
        te_read: bool = false,
    };

    ch: [2]Channel = .{ .{}, .{} },
    dmaor: u32 = 0,
    ae_read: bool = false,

    pub fn reset(self: *Dmac) void {
        self.* = .{};
    }

    pub fn isChannelActive(self: *const Dmac, idx: usize, dreq: bool) bool {
        if ((self.dmaor & 0x07) != 0x01) return false; // Requires DME=1, NMIF=0, AE=0
        const c = self.ch[idx];
        if ((c.chcr & 0x03) != 0x01) return false; // Requires DE=1, TE=0
        const auto_request = (c.chcr & 0x0200) != 0;
        return auto_request or dreq;
    }

    pub fn channelInterruptPending(self: *const Dmac, idx: usize) bool {
        return (self.ch[idx].chcr & 0x06) == 0x06; // IE and TE both set
    }

    inline fn advanceAddr(addr: u32, mode: u32, unit: u32) u32 {
        return switch (mode) {
            1 => addr +% unit,
            2 => addr -% unit,
            else => addr,
        };
    }

    pub fn stepUnit(self: *Dmac, idx: usize, bus: anytype) void {
        const c = &self.ch[idx];
        const ts = (c.chcr >> 10) & 0x03;
        const sm = (c.chcr >> 12) & 0x03;
        const dm = (c.chcr >> 14) & 0x03;

        switch (ts) {
            0 => {
                const v = bus.dmaRead8(c.sar);
                bus.dmaWrite8(c.dar, v);
                c.sar = advanceAddr(c.sar, sm, 1);
                c.dar = advanceAddr(c.dar, dm, 1);
                c.tcr = (c.tcr -% 1) & 0x00FF_FFFF;
                if (c.tcr == 0) c.chcr |= 0x02;
            },
            1 => {
                const v = bus.dmaRead16(c.sar);
                bus.dmaWrite16(c.dar, v);
                c.sar = advanceAddr(c.sar, sm, 2);
                c.dar = advanceAddr(c.dar, dm, 2);
                c.tcr = (c.tcr -% 1) & 0x00FF_FFFF;
                if (c.tcr == 0) c.chcr |= 0x02;
            },
            2 => {
                const v = bus.dmaRead32(c.sar);
                bus.dmaWrite32(c.dar, v);
                c.sar = advanceAddr(c.sar, sm, 4);
                c.dar = advanceAddr(c.dar, dm, 4);
                c.tcr = (c.tcr -% 1) & 0x00FF_FFFF;
                if (c.tcr == 0) c.chcr |= 0x02;
            },
            3 => {
                var i: u32 = 0;
                while (i < 4) : (i += 1) {
                    const v = bus.dmaRead32(c.sar);
                    bus.dmaWrite32(c.dar, v);
                    c.sar = advanceAddr(c.sar, sm, 4);
                    c.dar = advanceAddr(c.dar, dm, 4);
                }
                const remaining = if (c.tcr == 0) @as(u32, 0x0100_0000) else c.tcr;
                if (remaining <= 4) {
                    c.tcr = 0;
                    c.chcr |= 0x02;
                } else {
                    c.tcr = (remaining - 4) & 0x00FF_FFFF;
                }
            },
            else => unreachable,
        }
    }

    pub fn read32(self: *Dmac, addr: u32) u32 {
        return switch (addr) {
            0xFFFF_FF80 => self.ch[0].sar,
            0xFFFF_FF84 => self.ch[0].dar,
            0xFFFF_FF88 => self.ch[0].tcr,
            0xFFFF_FF8C => {
                if ((self.ch[0].chcr & 0x02) != 0) self.ch[0].te_read = true;
                return self.ch[0].chcr;
            },
            0xFFFF_FF90 => self.ch[1].sar,
            0xFFFF_FF94 => self.ch[1].dar,
            0xFFFF_FF98 => self.ch[1].tcr,
            0xFFFF_FF9C => {
                if ((self.ch[1].chcr & 0x02) != 0) self.ch[1].te_read = true;
                return self.ch[1].chcr;
            },
            0xFFFF_FFA0 => self.ch[0].vcrdma,
            0xFFFF_FFA8 => self.ch[1].vcrdma,
            0xFFFF_FFB0 => {
                if ((self.dmaor & 0x04) != 0) self.ae_read = true;
                return self.dmaor;
            },
            else => 0,
        };
    }

    pub fn write32(self: *Dmac, addr: u32, value: u32) void {
        switch (addr) {
            0xFFFF_FF80 => self.ch[0].sar = value,
            0xFFFF_FF84 => self.ch[0].dar = value,
            0xFFFF_FF88 => self.ch[0].tcr = value & 0x00FF_FFFF,
            0xFFFF_FF8C => self.writeChcr(0, value),
            0xFFFF_FF90 => self.ch[1].sar = value,
            0xFFFF_FF94 => self.ch[1].dar = value,
            0xFFFF_FF98 => self.ch[1].tcr = value & 0x00FF_FFFF,
            0xFFFF_FF9C => self.writeChcr(1, value),
            0xFFFF_FFA0 => self.ch[0].vcrdma = @truncate(value),
            0xFFFF_FFA8 => self.ch[1].vcrdma = @truncate(value),
            0xFFFF_FFB0 => {
                const keep_ae = (self.dmaor & 0x04) != 0 and (!self.ae_read or (value & 0x04) != 0);
                self.dmaor = (value & 0x0000_000B) | (if (keep_ae) @as(u32, 0x04) else 0);
                if (!keep_ae) self.ae_read = false;
            },
            else => {},
        }
    }

    fn writeChcr(self: *Dmac, idx: usize, value: u32) void {
        const c = &self.ch[idx];
        const keep_te = (c.chcr & 0x02) != 0 and (!c.te_read or (value & 0x02) != 0);
        c.chcr = (value & ~@as(u32, 0x02)) | (if (keep_te) @as(u32, 0x02) else 0);
        if (!keep_te) c.te_read = false;
    }
};

pub const Intc = struct {
    pub const PendingInterrupt = struct {
        level: u4,
        vector: u8,
    };

    icr: u16 = 0,
    ipra: u16 = 0,
    iprb: u16 = 0,
    vcra: u16 = 0,
    vcrb: u16 = 0,
    vcrc: u16 = 0,
    vcrd: u16 = 0,
    vcrwdt: u16 = 0,

    pub fn reset(self: *Intc) void {
        self.* = .{};
    }

    pub fn highestPendingInterrupt(
        self: *const Intc,
        external_level: u4,
        divu: *const Divu,
        dmac: *const Dmac,
        frt: *const Frt,
        wdt: *const Wdt,
    ) ?PendingInterrupt {
        var best: ?PendingInterrupt = null;

        if (external_level > 0) {
            best = .{
                .level = external_level,
                .vector = 64 + (@as(u8, external_level) >> 1),
            };
        }

        const consider = struct {
            fn f(cur: *?PendingInterrupt, level: u4, vector: u8) void {
                if (level == 0) return;
                if (cur.*) |existing| {
                    if (level <= existing.level) return;
                }
                cur.* = .{ .level = level, .vector = vector };
            }
        }.f;

        if (divu.interruptPending()) {
            consider(&best, @truncate(self.ipra >> 12), @truncate(divu.vcrdiv & 0x7F));
        }
        if (dmac.channelInterruptPending(0)) {
            consider(&best, @truncate((self.ipra >> 8) & 0xF), dmac.ch[0].vcrdma & 0x7F);
        }
        if (dmac.channelInterruptPending(1)) {
            consider(&best, @truncate((self.ipra >> 8) & 0xF), dmac.ch[1].vcrdma & 0x7F);
        }
        if (wdt.interruptPending()) {
            consider(&best, @truncate((self.ipra >> 4) & 0xF), @truncate((self.vcrwdt >> 8) & 0x7F));
        }
        if (frt.iciPending()) {
            consider(&best, @truncate((self.iprb >> 8) & 0xF), @truncate((self.vcrc >> 8) & 0x7F));
        }
        if (frt.ociPending()) {
            consider(&best, @truncate((self.iprb >> 8) & 0xF), @truncate(self.vcrc & 0x7F));
        }
        if (frt.oviPending()) {
            consider(&best, @truncate((self.iprb >> 8) & 0xF), @truncate((self.vcrd >> 8) & 0x7F));
        }

        return best;
    }
};

pub const Ubc = struct {
    bara: u32 = 0,
    bamra: u32 = 0,
    bbra: u16 = 0,
    barb: u32 = 0,
    bamrb: u32 = 0,
    bbrb: u16 = 0,
    bdrb: u32 = 0,
    bdmrb: u32 = 0,
    brcr: u16 = 0,

    pub fn reset(self: *Ubc) void {
        self.* = .{};
    }
};

pub const Sci = struct {
    smr: u8 = 0,
    brr: u8 = 0xFF,
    scr: u8 = 0,
    tdr: u8 = 0xFF,
    ssr: u8 = 0x84,
    rdr: u8 = 0,

    pub fn reset(self: *Sci) void {
        self.* = .{};
    }
};

pub const Bsc = struct {
    bcr1: u32 = 0x03F0,
    bcr2: u32 = 0x00FC,
    wcr: u32 = 0xAAFF,
    mcr: u32 = 0,
    rtcsr: u32 = 0,
    rtcnt: u32 = 0,
    rtcor: u32 = 0,

    pub fn reset(self: *Bsc) void {
        self.* = .{};
    }
};

test "divu 32/32, 64/32, overflow, and divide-by-zero" {
    const t = std.testing;
    var divu = Divu{};

    // 32/32 signed: -100 / 7 => q = -14, r = -2
    divu.write32(0x00, @bitCast(@as(i32, 7)));
    divu.write32(0x04, @bitCast(@as(i32, -100)));
    try t.expectEqual(@as(i32, -14), @as(i32, @bitCast(divu.read32(0x14))));
    try t.expectEqual(@as(i32, -2), @as(i32, @bitCast(divu.read32(0x10))));
    try t.expectEqual(@as(u32, 0), divu.dvcr & 1);

    // 64/32 signed: (1 << 32) / 2 => q = 0x80000000 -> overflow!
    divu.write32(0x00, 2);
    divu.write32(0x10, 1);
    divu.write32(0x14, 0);
    try t.expectEqual(@as(u32, 1), divu.dvcr & 1);
    try t.expectEqual(@as(u32, 0x7FFF_FFFF), divu.dvdntl);

    // Clear OVF by writing 0, enable OVFIE.
    divu.write32(0x08, 0x02);
    try t.expectEqual(@as(u32, 0x02), divu.dvcr);

    // Divide by zero triggers OVF and interruptPending.
    divu.write32(0x00, 0);
    divu.write32(0x04, @bitCast(@as(i32, -5)));
    try t.expect(divu.interruptPending());
    try t.expectEqual(@as(u32, 0x8000_0000), divu.dvdntl);
}

test "frt prescaler, ocra match with clear, and overflow" {
    const t = std.testing;
    var frt = Frt{};

    frt.write8(0xFFFF_FE10, 0x0A); // OCIAE | OVIE
    frt.write8(0xFFFF_FE11, 0x01); // CCLRA
    frt.write8(0xFFFF_FE14, 0x00);
    frt.write8(0xFFFF_FE15, 0x03); // OCRA = 3

    frt.tick(8 * 4);
    try t.expect((frt.ftcsr & 0x08) != 0);
    try t.expect(frt.ociPending());
    try t.expectEqual(@as(u16, 1), frt.frc);

    // Clear OCFA after reading FTCSR.
    _ = frt.read8(0xFFFF_FE11);
    frt.write8(0xFFFF_FE11, 0x01);
    try t.expect(!frt.ociPending());
}

test "wdt password writes and interval overflow" {
    const t = std.testing;
    var wdt = Wdt{};

    wdt.write16(0xFFFF_FE80, 0x5AFE); // WTCNT = 0xFE
    wdt.write16(0xFFFF_FE80, 0xA520); // WTCSR = TME (div=2)
    wdt.tick(4);
    try t.expectEqual(@as(u8, 0x00), wdt.wtcnt);
    try t.expect(wdt.interruptPending());
}

test "dmac transfers, dreq gating, and interrupt" {
    const t = std.testing;
    const MockBus = struct {
        mem: [64]u8 = @splat(0),
        pub fn dmaRead8(self: *@This(), addr: u32) u8 {
            return self.mem[addr & 63];
        }
        pub fn dmaRead16(self: *@This(), addr: u32) u16 {
            const a = addr & 62;
            return (@as(u16, self.mem[a]) << 8) | self.mem[a + 1];
        }
        pub fn dmaRead32(self: *@This(), addr: u32) u32 {
            const a = addr & 60;
            return std.mem.readInt(u32, self.mem[a..][0..4], .big);
        }
        pub fn dmaWrite8(self: *@This(), addr: u32, v: u8) void {
            self.mem[addr & 63] = v;
        }
        pub fn dmaWrite16(self: *@This(), addr: u32, v: u16) void {
            const a = addr & 62;
            self.mem[a] = @truncate(v >> 8);
            self.mem[a + 1] = @truncate(v);
        }
        pub fn dmaWrite32(self: *@This(), addr: u32, v: u32) void {
            const a = addr & 60;
            std.mem.writeInt(u32, self.mem[a..][0..4], v, .big);
        }
    };

    var bus = MockBus{};
    bus.mem[0] = 0xDE;
    bus.mem[1] = 0xAD;
    bus.mem[2] = 0xBE;
    bus.mem[3] = 0xEF;

    var dmac = Dmac{};
    dmac.write32(0xFFFF_FFB0, 0x01); // DME
    dmac.write32(0xFFFF_FF80, 0); // SAR0 = 0
    dmac.write32(0xFFFF_FF84, 16); // DAR0 = 16
    dmac.write32(0xFFFF_FF88, 1); // TCR0 = 1
    dmac.write32(0xFFFF_FFA0, 72); // VCRDMA0 = 72
    // DM=inc (1), SM=inc (1), TS=4-byte (2), AR=0, IE=1, DE=1 => 0x5805
    dmac.write32(0xFFFF_FF8C, 0x5805);

    try t.expect(!dmac.isChannelActive(0, false));
    try t.expect(dmac.isChannelActive(0, true));

    dmac.stepUnit(0, &bus);
    try t.expectEqual(@as(u32, 0xDEAD_BEEF), bus.dmaRead32(16));
    try t.expect(!dmac.isChannelActive(0, true));
    try t.expect(dmac.channelInterruptPending(0));
}

test "intc priority selection and ubc scratch registers" {
    const t = std.testing;
    var intc = Intc{};
    var divu = Divu{};
    var dmac = Dmac{};
    var frt = Frt{};
    var wdt = Wdt{};

    intc.ipra = 0x4800; // DIVU=4, DMAC=8
    divu.vcrdiv = 70;
    divu.dvcr = 3; // pending
    dmac.ch[0].vcrdma = 72;
    dmac.ch[0].chcr = 0x06; // IE | TE

    const p1 = intc.highestPendingInterrupt(6, &divu, &dmac, &frt, &wdt).?;
    try t.expectEqual(@as(u4, 8), p1.level);
    try t.expectEqual(@as(u8, 72), p1.vector);

    const p2 = intc.highestPendingInterrupt(10, &divu, &dmac, &frt, &wdt).?;
    try t.expectEqual(@as(u4, 10), p2.level);
    try t.expectEqual(@as(u8, 69), p2.vector);

    var ubc = Ubc{};
    ubc.bara = 0x1234_5678;
    ubc.barb = 0x9ABC_DEF0;
    try t.expectEqual(@as(u32, 0x1234_5678), ubc.bara);
    try t.expectEqual(@as(u32, 0x9ABC_DEF0), ubc.barb);
}
