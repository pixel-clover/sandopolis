//! Sega 32X timing constants and master-to-SH2 clock converter.
//!
//! The 32X SH-2 CPUs run at 3/7 of the Genesis master clock
//! (~23.011361 MHz NTSC / ~22.801467 MHz PAL). `Sh2Sync` tracks the exact
//! rational remainder so long runs never drift.

const std = @import("std");
const genesis_clock = @import("../clock.zig");

pub fn sh2ClockHz(pal_mode: bool) u64 {
    const master = if (pal_mode) genesis_clock.master_clock_pal else genesis_clock.master_clock_ntsc;
    return (master * 3) / 7;
}

pub const Sh2Sync = struct {
    remainder: u64 = 0,
    credit: u64 = 0,
    total_sh2_cycles: u64 = 0,

    pub fn reset(self: *Sh2Sync) void {
        self.* = .{};
    }

    pub fn addMaster(self: *Sh2Sync, master_cycles: u32) u64 {
        const numer = self.remainder + @as(u64, master_cycles) * 3;
        const whole = numer / 7;
        self.remainder = numer % 7;
        self.credit += whole;
        self.total_sh2_cycles += whole;
        return whole;
    }

    pub fn consume(self: *Sh2Sync, sh2_cycles: u64) void {
        self.credit -= @min(self.credit, sh2_cycles);
    }

    pub fn drain(self: *Sh2Sync) void {
        self.credit = 0;
    }
};

test "sh2 sync converts master cycles at exact 3/7 ratio without drift" {
    const t = std.testing;
    var sync = Sh2Sync{};
    const step: u32 = 100;
    var i: u32 = 0;
    while (i < 700) : (i += 1) {
        _ = sync.addMaster(step);
    }
    // 70,000 master cycles * 3 / 7 = 30,000 SH-2 cycles, 0 remainder.
    try t.expectEqual(@as(u64, 30_000), sync.total_sh2_cycles);
    try t.expectEqual(@as(u64, 0), sync.remainder);

    sync.consume(12_000);
    try t.expectEqual(@as(u64, 18_000), sync.credit);
    sync.consume(50_000);
    try t.expectEqual(@as(u64, 0), sync.credit);
}
