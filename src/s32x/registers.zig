//! Sega 32X system registers, SH-2 interrupt controller, COMM ports, and DREQ FIFO.

const std = @import("std");
const S32xVdp = @import("vdp.zig").S32xVdp;

pub const WhichCpu = enum { master, slave };

pub const Sh2Interrupts = struct {
    reset_pending: bool = false,
    v_pending: bool = false,
    v_enabled: bool = false,
    h_pending: bool = false,
    h_enabled: bool = false,
    cmd_pending: bool = false,
    cmd_enabled: bool = false,
    pwm_pending: bool = false,
    pwm_enabled: bool = false,
    current_level: u4 = 0,

    pub fn updateLevel(self: *Sh2Interrupts) void {
        self.current_level = if (self.reset_pending)
            14
        else if (self.v_pending and self.v_enabled)
            12
        else if (self.h_pending)
            10
        else if (self.cmd_pending and self.cmd_enabled)
            8
        else if (self.pwm_pending)
            6
        else
            0;
    }

    pub fn maskBits(self: *const Sh2Interrupts) u16 {
        return (@as(u16, @intFromBool(self.v_enabled)) << 3) |
            (@as(u16, @intFromBool(self.h_enabled)) << 2) |
            (@as(u16, @intFromBool(self.cmd_enabled)) << 1) |
            @intFromBool(self.pwm_enabled);
    }

    pub fn writeMaskBits(self: *Sh2Interrupts, value: u16) void {
        self.v_enabled = (value & 0x08) != 0;
        self.h_enabled = (value & 0x04) != 0;
        self.cmd_enabled = (value & 0x02) != 0;
        self.pwm_enabled = (value & 0x01) != 0;
        self.updateLevel();
    }

    pub fn clearReset(self: *Sh2Interrupts) void {
        self.reset_pending = false;
        self.updateLevel();
    }

    pub fn clearV(self: *Sh2Interrupts) void {
        // VINT flag only clears when VINT is enabled.
        if (self.v_enabled) self.v_pending = false;
        self.updateLevel();
    }

    pub fn clearH(self: *Sh2Interrupts) void {
        self.h_pending = false;
        self.updateLevel();
    }

    pub fn clearCmd(self: *Sh2Interrupts) void {
        self.cmd_pending = false;
        self.updateLevel();
    }

    pub fn clearPwm(self: *Sh2Interrupts) void {
        self.pwm_pending = false;
        self.updateLevel();
    }
};

pub const DmaFifo = struct {
    blocks: [2][4]u16 = @splat(@splat(0)),
    ready: [2]bool = .{ false, false },
    m68k_block: u1 = 0,
    m68k_idx: u2 = 0,
    sh2_block: u1 = 0,
    sh2_idx: u2 = 0,

    pub fn clear(self: *DmaFifo) void {
        self.* = .{};
    }

    pub fn isFull(self: *const DmaFifo) bool {
        return self.ready[self.m68k_block];
    }

    pub fn sh2IsEmpty(self: *const DmaFifo) bool {
        return !self.ready[self.sh2_block];
    }

    pub fn push(self: *DmaFifo, value: u16) void {
        self.blocks[self.m68k_block][self.m68k_idx] = value;
        if (self.m68k_idx == 3) {
            self.ready[self.m68k_block] = true;
            self.m68k_block ^= 1;
            self.m68k_idx = 0;
        } else {
            self.m68k_idx += 1;
        }
    }

    pub fn pop(self: *DmaFifo) u16 {
        const value = self.blocks[self.sh2_block][self.sh2_idx];
        if (self.sh2_idx == 3) {
            self.ready[self.sh2_block] = false;
            self.sh2_block ^= 1;
            self.sh2_idx = 0;
        } else {
            self.sh2_idx += 1;
        }
        return value;
    }
};

pub const SystemRegisters = struct {
    adapter_enabled: bool = false,
    reset_sh2: bool = true,
    vdp_access_sh2: bool = false,
    m68k_rom_bank: u2 = 0,
    comm: [8]u16 = @splat(0),
    master_irq: Sh2Interrupts = .{},
    slave_irq: Sh2Interrupts = .{},
    sega_tv: u16 = 0,

    rv: bool = false,
    dreq_bit1: bool = false,
    dma_active: bool = false,
    dma_src: u32 = 0,
    dma_dst: u32 = 0,
    dma_len: u16 = 0xFFFF,
    fifo: DmaFifo = .{},

    pub fn reset(self: *SystemRegisters) void {
        self.* = .{};
    }

    pub fn notifyVBlankStart(self: *SystemRegisters) void {
        self.master_irq.v_pending = true;
        self.slave_irq.v_pending = true;
        self.master_irq.updateLevel();
        self.slave_irq.updateLevel();
    }

    pub fn notifyVBlankEnd(self: *SystemRegisters) void {
        self.master_irq.v_pending = false;
        self.slave_irq.v_pending = false;
        self.master_irq.updateLevel();
        self.slave_irq.updateLevel();
    }

    pub fn notifyHInterrupt(self: *SystemRegisters) void {
        self.master_irq.h_pending = self.master_irq.h_pending or self.master_irq.h_enabled;
        self.slave_irq.h_pending = self.slave_irq.h_pending or self.slave_irq.h_enabled;
        self.master_irq.updateLevel();
        self.slave_irq.updateLevel();
    }

    pub fn notifyPwmTimer(self: *SystemRegisters) void {
        self.master_irq.pwm_pending = self.master_irq.pwm_pending or self.master_irq.pwm_enabled;
        self.slave_irq.pwm_pending = self.slave_irq.pwm_pending or self.slave_irq.pwm_enabled;
        self.master_irq.updateLevel();
        self.slave_irq.updateLevel();
    }

    pub fn m68kRead16(self: *const SystemRegisters, addr: u32) u16 {
        return switch (addr & 0xFF) {
            0x00 => (@as(u16, @intFromBool(self.vdp_access_sh2)) << 15) |
                0x0080 |
                (@as(u16, @intFromBool(!self.reset_sh2)) << 1) |
                @intFromBool(self.adapter_enabled),
            0x02 => (@as(u16, @intFromBool(self.slave_irq.cmd_pending)) << 1) |
                @intFromBool(self.master_irq.cmd_pending),
            0x04 => self.m68k_rom_bank,
            0x06 => (@as(u16, @intFromBool(self.fifo.isFull())) << 7) |
                (@as(u16, @intFromBool(self.dma_active)) << 2) |
                (@as(u16, @intFromBool(self.dreq_bit1)) << 1) |
                @intFromBool(self.rv),
            0x08 => @truncate(self.dma_src >> 16),
            0x0A => @truncate(self.dma_src),
            0x0C => @truncate(self.dma_dst >> 16),
            0x0E => @truncate(self.dma_dst),
            0x10 => self.dma_len,
            0x1A => self.sega_tv,
            0x20...0x2E => self.comm[@intCast(((addr & 0xFF) - 0x20) >> 1)],
            else => 0,
        };
    }

    /// Write a 16-bit 68K register. Returns `true` when `reset_sh2` transitioned
    /// from `true` (held in reset) to `false` (released to run).
    pub fn m68kWrite16(self: *SystemRegisters, addr: u32, value: u16) bool {
        switch (addr & 0xFF) {
            0x00 => {
                const was_reset = self.reset_sh2;
                self.adapter_enabled = (value & 0x0001) != 0;
                self.reset_sh2 = (value & 0x0002) == 0;
                self.vdp_access_sh2 = (value & 0x8000) != 0;
                return was_reset and !self.reset_sh2;
            },
            0x02 => {
                self.master_irq.cmd_pending = (value & 0x0001) != 0;
                self.slave_irq.cmd_pending = (value & 0x0002) != 0;
                self.master_irq.updateLevel();
                self.slave_irq.updateLevel();
            },
            0x04 => self.m68k_rom_bank = @truncate(value & 0x03),
            0x06 => {
                self.rv = (value & 0x0001) != 0;
                self.dreq_bit1 = (value & 0x0002) != 0;
                self.dma_active = (value & 0x0004) != 0;
                if (!self.dma_active) self.fifo.clear();
            },
            0x08 => self.dma_src = (self.dma_src & 0x0000_FFFF) | (@as(u32, value & 0xFF) << 16),
            0x0A => self.dma_src = (self.dma_src & 0xFFFF_0000) | value,
            0x0C => self.dma_dst = (self.dma_dst & 0x0000_FFFF) | (@as(u32, value & 0xFF) << 16),
            0x0E => self.dma_dst = (self.dma_dst & 0xFFFF_0000) | value,
            0x10 => self.dma_len = value & ~@as(u16, 3),
            0x12 => {
                if (self.dma_active) {
                    self.fifo.push(value);
                }
            },
            0x1A => self.sega_tv = value & 0x0101,
            0x20...0x2E => self.comm[@intCast(((addr & 0xFF) - 0x20) >> 1)] = value,
            else => {},
        }
        return false;
    }

    pub fn m68kWrite8(self: *SystemRegisters, addr: u32, value: u8) bool {
        const aligned = addr & ~@as(u32, 1);
        var word = self.m68kRead16(aligned);
        if ((addr & 1) == 0) {
            word = (word & 0x00FF) | (@as(u16, value) << 8);
        } else {
            word = (word & 0xFF00) | value;
        }
        return self.m68kWrite16(aligned, word);
    }

    pub fn sh2Read16(self: *SystemRegisters, addr: u32, which: WhichCpu, vdp: *const S32xVdp) u16 {
        const irq = switch (which) {
            .master => &self.master_irq,
            .slave => &self.slave_irq,
        };
        return switch (addr & 0xFF) {
            0x00 => (@as(u16, @intFromBool(self.vdp_access_sh2)) << 15) |
                (@as(u16, @intFromBool(self.adapter_enabled)) << 9) |
                (@as(u16, @intFromBool(vdp.hen_bit)) << 7) |
                irq.maskBits(),
            0x04 => vdp.h_interrupt_interval,
            0x06 => (@as(u16, @intFromBool(self.fifo.isFull())) << 15) |
                (@as(u16, @intFromBool(self.fifo.sh2IsEmpty())) << 14) |
                (@as(u16, @intFromBool(self.dma_active)) << 2) |
                (@as(u16, @intFromBool(self.dreq_bit1)) << 1) |
                @intFromBool(self.rv),
            0x08 => @truncate(self.dma_src >> 16),
            0x0A => @truncate(self.dma_src),
            0x0C => @truncate(self.dma_dst >> 16),
            0x0E => @truncate(self.dma_dst),
            0x10 => self.dma_len,
            0x12 => {
                self.dma_len -%= 1;
                if (self.dma_len == 0) {
                    self.dma_active = false;
                }
                return self.fifo.pop();
            },
            0x20...0x2E => self.comm[@intCast(((addr & 0xFF) - 0x20) >> 1)],
            else => 0,
        };
    }

    pub fn sh2Write16(self: *SystemRegisters, addr: u32, value: u16, which: WhichCpu, vdp: *S32xVdp) void {
        const irq = switch (which) {
            .master => &self.master_irq,
            .slave => &self.slave_irq,
        };
        switch (addr & 0xFF) {
            0x00 => {
                self.vdp_access_sh2 = (value & 0x8000) != 0;
                vdp.hen_bit = (value & 0x0080) != 0;
                irq.writeMaskBits(value);
            },
            0x02 => {}, // Standby
            0x04 => vdp.h_interrupt_interval = @truncate(value),
            0x14 => irq.clearReset(),
            0x16 => irq.clearV(),
            0x18 => irq.clearH(),
            0x1A => irq.clearCmd(),
            0x1C => irq.clearPwm(),
            0x20...0x2E => self.comm[@intCast(((addr & 0xFF) - 0x20) >> 1)] = value,
            else => {},
        }
    }

    pub fn sh2Write8(self: *SystemRegisters, addr: u32, value: u8, which: WhichCpu, vdp: *S32xVdp) void {
        const aligned = addr & ~@as(u32, 1);
        var word = self.sh2Read16(aligned, which, vdp);
        if ((addr & 1) == 0) {
            word = (word & 0x00FF) | (@as(u16, value) << 8);
        } else {
            word = (word & 0xFF00) | value;
        }
        self.sh2Write16(aligned, word, which, vdp);
    }
};

test "32x dreq fifo 4-word block handoff and length-zero deactivation" {
    const t = std.testing;
    var regs = SystemRegisters{};
    var vdp = S32xVdp{};

    _ = regs.m68kWrite16(0xA15110, 4);
    _ = regs.m68kWrite16(0xA15106, 0x0004); // dma_active = 1
    try t.expect(regs.fifo.sh2IsEmpty());
    try t.expect(!regs.fifo.isFull());

    _ = regs.m68kWrite16(0xA15112, 0x1111);
    _ = regs.m68kWrite16(0xA15112, 0x2222);
    _ = regs.m68kWrite16(0xA15112, 0x3333);
    try t.expect(regs.fifo.sh2IsEmpty());
    _ = regs.m68kWrite16(0xA15112, 0x4444);
    try t.expect(!regs.fifo.sh2IsEmpty());
    try t.expect(!regs.fifo.isFull()); // Second 4-word block still free

    try t.expectEqual(@as(u16, 0x1111), regs.sh2Read16(0x4012, .master, &vdp));
    try t.expectEqual(@as(u16, 0x2222), regs.sh2Read16(0x4012, .master, &vdp));
    try t.expectEqual(@as(u16, 0x3333), regs.sh2Read16(0x4012, .master, &vdp));
    try t.expectEqual(@as(u16, 0x4444), regs.sh2Read16(0x4012, .master, &vdp));
    try t.expect(!regs.dma_active);
    try t.expect(regs.fifo.sh2IsEmpty());
}

test "32x interrupt priorities, clear semantics, and comm ports" {
    const t = std.testing;
    var regs = SystemRegisters{};
    var vdp = S32xVdp{};

    regs.sh2Write16(0x4000, 0x000F, .master, &vdp); // Enable V, H, CMD, PWM
    regs.notifyPwmTimer();
    try t.expectEqual(@as(u4, 6), regs.master_irq.current_level);
    _ = regs.m68kWrite16(0xA15102, 0x0001); // CMD to master
    try t.expectEqual(@as(u4, 8), regs.master_irq.current_level);
    regs.notifyHInterrupt();
    try t.expectEqual(@as(u4, 10), regs.master_irq.current_level);
    regs.notifyVBlankStart();
    try t.expectEqual(@as(u4, 12), regs.master_irq.current_level);

    regs.sh2Write16(0x4016, 0, .master, &vdp);
    try t.expectEqual(@as(u4, 10), regs.master_irq.current_level);
    regs.sh2Write16(0x4018, 0, .master, &vdp);
    try t.expectEqual(@as(u4, 8), regs.master_irq.current_level);

    _ = regs.m68kWrite16(0xA15120, 0xCAFE);
    try t.expectEqual(@as(u16, 0xCAFE), regs.sh2Read16(0x4020, .slave, &vdp));
}
