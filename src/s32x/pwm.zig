//! Sega 32X PWM sound chip: dual 3-entry FIFOs, programmable cycle timer,
//! DREQ1 pacing, and 44.1 kHz stereo sample output.

const std = @import("std");
const s32x_clock = @import("clock.zig");

pub const max_pwm_frames: u32 = 2048;

pub const PwmFifo = struct {
    items: [3]u16 = @splat(0),
    head: u8 = 0,
    len: u8 = 0,

    pub fn push(self: *PwmFifo, value: u16) void {
        if (self.len == 3) {
            self.head = (self.head + 1) % 3;
            self.len = 2;
        }
        const tail: usize = (@as(usize, self.head) + @as(usize, self.len)) % 3;
        self.items[tail] = value;
        self.len += 1;
    }

    pub fn pop(self: *PwmFifo) ?u16 {
        if (self.len == 0) return null;
        const val = self.items[self.head];
        self.head = (self.head + 1) % 3;
        self.len -= 1;
        return val;
    }

    pub fn isEmpty(self: *const PwmFifo) bool {
        return self.len == 0;
    }

    pub fn isFull(self: *const PwmFifo) bool {
        return self.len == 3;
    }
};

pub const S32xPwm = struct {
    timer_interval: u4 = 0,
    dreq1_enabled: bool = false,
    r_out: u2 = 0,
    l_out: u2 = 0,

    cycle_register: u16 = 0,
    l_fifo: PwmFifo = .{},
    r_fifo: PwmFifo = .{},
    l_output: u16 = 0,
    r_output: u16 = 0,

    cycle_counter: u32 = 0,
    timer_counter: u8 = 0,
    dreq1: bool = false,

    sample_accum: u64 = 0,
    frames: [max_pwm_frames][2]i16 = @splat(.{ 0, 0 }),
    frame_count: u32 = 0,

    pub fn reset(self: *S32xPwm) void {
        self.* = .{};
    }

    inline fn effectiveInterval(self: *const S32xPwm) u8 {
        return if (self.timer_interval == 0) 16 else self.timer_interval;
    }

    inline fn controlWord(self: *const S32xPwm) u16 {
        return (@as(u16, self.timer_interval) << 8) |
            (@as(u16, @intFromBool(self.dreq1_enabled)) << 7) |
            (@as(u16, self.r_out) << 2) |
            self.l_out;
    }

    inline fn fifoStatus(fifo: *const PwmFifo) u16 {
        return (@as(u16, @intFromBool(fifo.isFull())) << 15) |
            (@as(u16, @intFromBool(fifo.isEmpty())) << 14);
    }

    pub fn read(self: *const S32xPwm, offset: u32) u16 {
        return switch (offset & 0x0E) {
            0x00 => self.controlWord(),
            0x02 => self.cycle_register,
            0x04 => fifoStatus(&self.l_fifo),
            0x06 => fifoStatus(&self.r_fifo),
            0x08 => (@as(u16, @intFromBool(self.l_fifo.isFull() or self.r_fifo.isFull())) << 15) |
                (@as(u16, @intFromBool(self.l_fifo.isEmpty() and self.r_fifo.isEmpty())) << 14),
            else => 0,
        };
    }

    pub fn m68kWrite(self: *S32xPwm, offset: u32, value: u16) void {
        switch (offset & 0x0E) {
            0x00 => {
                // 68K can only update output directions, not timer interval or DREQ1.
                self.r_out = @truncate((value >> 2) & 0x03);
                self.l_out = @truncate(value & 0x03);
            },
            0x02 => self.cycle_register = value & 0x0FFF,
            0x04 => self.l_fifo.push(value & 0x0FFF),
            0x06 => self.r_fifo.push(value & 0x0FFF),
            0x08 => {
                const v = value & 0x0FFF;
                self.l_fifo.push(v);
                self.r_fifo.push(v);
            },
            else => {},
        }
    }

    pub fn sh2Write(self: *S32xPwm, offset: u32, value: u16) void {
        switch (offset & 0x0E) {
            0x00 => {
                self.timer_interval = @truncate((value >> 8) & 0x0F);
                self.dreq1_enabled = (value & 0x0080) != 0;
                if (!self.dreq1_enabled) self.dreq1 = false;
                self.r_out = @truncate((value >> 2) & 0x03);
                self.l_out = @truncate(value & 0x03);
            },
            0x02 => self.cycle_register = value & 0x0FFF,
            0x04 => self.l_fifo.push(value & 0x0FFF),
            0x06 => self.r_fifo.push(value & 0x0FFF),
            0x08 => {
                const v = value & 0x0FFF;
                self.l_fifo.push(v);
                self.r_fifo.push(v);
            },
            else => {},
        }
    }

    pub fn dreq1Active(self: *const S32xPwm) bool {
        return self.dreq1 and self.dreq1_enabled and (!self.l_fifo.isFull() or !self.r_fifo.isFull());
    }

    fn pulseToSample(pulse: u16, period: u32) i32 {
        if (period == 0) return 0;
        const clamped = @min(@as(u32, pulse), period);
        const scaled: i32 = @intCast((clamped * 32768) / period);
        return scaled - 16384;
    }

    fn currentStereoSample(self: *const S32xPwm) [2]i16 {
        const eff_cycle: u32 = if (self.cycle_register == 0) 4096 else self.cycle_register;
        if (eff_cycle <= 1) return .{ 0, 0 };
        const period = eff_cycle - 1;

        var left: i32 = 0;
        var right: i32 = 0;

        const l_val = pulseToSample(self.l_output, period);
        switch (self.l_out) {
            1 => left += l_val,
            2 => right += l_val,
            else => {},
        }

        const r_val = pulseToSample(self.r_output, period);
        switch (self.r_out) {
            1 => right += r_val,
            2 => left += r_val,
            else => {},
        }

        return .{
            @intCast(std.math.clamp(left, std.math.minInt(i16), std.math.maxInt(i16))),
            @intCast(std.math.clamp(right, std.math.minInt(i16), std.math.maxInt(i16))),
        };
    }

    /// Advance PWM by `sh2_cycles`. Returns `true` when the PWM timer IRQ fires.
    pub fn tick(self: *S32xPwm, sh2_cycles: u32, pal_mode: bool) bool {
        var irq_fired = false;

        const eff_cycle: u32 = if (self.cycle_register == 0) 4096 else self.cycle_register;
        const active = eff_cycle > 1 and (self.l_out == 1 or self.l_out == 2 or self.r_out == 1 or self.r_out == 2);
        if (active) {
            const period = eff_cycle - 1;
            self.cycle_counter += sh2_cycles;
            while (self.cycle_counter >= period) {
                self.cycle_counter -= period;
                if (self.l_fifo.pop()) |v| self.l_output = v;
                if (self.r_fifo.pop()) |v| self.r_output = v;

                self.timer_counter += 1;
                if (self.timer_counter >= self.effectiveInterval()) {
                    self.timer_counter = 0;
                    irq_fired = true;
                    if (self.dreq1_enabled) {
                        self.dreq1 = true;
                    }
                }
            }
        } else {
            self.cycle_counter = 0;
        }

        const sh2_hz = s32x_clock.sh2ClockHz(pal_mode);
        self.sample_accum += @as(u64, sh2_cycles) * 44_100;
        while (self.sample_accum >= sh2_hz) {
            self.sample_accum -= sh2_hz;
            if (self.frame_count < max_pwm_frames) {
                self.frames[self.frame_count] = self.currentStereoSample();
                self.frame_count += 1;
            }
        }

        return irq_fired;
    }

    pub fn takeFrames(self: *S32xPwm) []const [2]i16 {
        const out = self.frames[0..self.frame_count];
        self.frame_count = 0;
        return out;
    }
};

test "32x pwm fifo status, mono write, timer irq, and 44.1khz output" {
    const t = std.testing;
    var pwm = S32xPwm{};

    // Initially empty.
    try t.expectEqual(@as(u16, 0x4000), pwm.read(0x04));
    try t.expectEqual(@as(u16, 0x4000), pwm.read(0x08));

    // Mono write pushes to both L and R FIFOs.
    pwm.sh2Write(0x08, 500);
    pwm.sh2Write(0x08, 600);
    pwm.sh2Write(0x08, 700);
    try t.expectEqual(@as(u16, 0x8000), pwm.read(0x04)); // full
    try t.expectEqual(@as(u16, 0x8000), pwm.read(0x06)); // full

    // Configure interval=2, DREQ1=1, L=same(1), R=same(1), cycle=1001 (period=1000).
    pwm.sh2Write(0x00, 0x0285);
    pwm.sh2Write(0x02, 1001);

    try t.expect(!pwm.tick(1000, false));
    try t.expectEqual(@as(u16, 500), pwm.l_output);
    try t.expect(pwm.tick(1000, false));
    try t.expectEqual(@as(u16, 600), pwm.l_output);
    try t.expect(pwm.dreq1Active());

    // Advance enough cycles to generate 44.1 kHz samples.
    _ = pwm.tick(23_011, false);
    const frames = pwm.takeFrames();
    try t.expect(frames.len >= 40);
    try t.expectEqual(@as(u32, 0), pwm.frame_count);
}
