//! Hitachi SH7604 (SH-2) CPU core for Sega 32X.

const std = @import("std");
const CpuCache = @import("cache.zig").CpuCache;
const peripherals = @import("peripherals.zig");
const Divu = peripherals.Divu;
const Dmac = peripherals.Dmac;
const Frt = peripherals.Frt;
const Wdt = peripherals.Wdt;
const Intc = peripherals.Intc;
const Ubc = peripherals.Ubc;
const Sci = peripherals.Sci;
const Bsc = peripherals.Bsc;
const instructions = @import("instructions.zig");

pub const StatusRegister = struct {
    t: bool = false,
    s: bool = false,
    imask: u4 = 15,
    q: bool = false,
    m: bool = false,

    pub fn toU32(self: StatusRegister) u32 {
        return (@as(u32, @intFromBool(self.m)) << 9) |
            (@as(u32, @intFromBool(self.q)) << 8) |
            (@as(u32, self.imask) << 4) |
            (@as(u32, @intFromBool(self.s)) << 1) |
            @intFromBool(self.t);
    }

    pub fn fromU32(val: u32) StatusRegister {
        return .{
            .t = (val & 0x0001) != 0,
            .s = (val & 0x0002) != 0,
            .imask = @truncate((val >> 4) & 0x0F),
            .q = (val & 0x0100) != 0,
            .m = (val & 0x0200) != 0,
        };
    }
};

pub const Sh2 = struct {
    r: [16]u32 = @splat(0),
    sr: StatusRegister = .{},
    gbr: u32 = 0,
    vbr: u32 = 0,
    mach: u32 = 0,
    macl: u32 = 0,
    pr: u32 = 0,
    pc: u32 = 0,
    next_pc: u32 = 0,
    next_op_in_delay_slot: bool = false,
    sleep: bool = false,
    nmi_pending: bool = false,

    cache: CpuCache = .{},
    divu: Divu = .{},
    dmac: Dmac = .{},
    frt: Frt = .{},
    wdt: Wdt = .{},
    intc: Intc = .{},
    ubc: Ubc = .{},
    sci: Sci = .{},
    bsc: Bsc = .{},
    sbycr: u8 = 0,

    pub fn reset(self: *Sh2, bus: anytype) void {
        self.r = @splat(0);
        self.sr = .{ .imask = 15 };
        self.gbr = 0;
        self.vbr = 0;
        self.mach = 0;
        self.macl = 0;
        self.pr = 0;
        self.next_op_in_delay_slot = false;
        self.sleep = false;
        self.nmi_pending = false;
        self.sbycr = 0;

        self.cache.reset();
        self.divu.reset();
        self.dmac.reset();
        self.frt.reset();
        self.wdt.reset();
        self.intc.reset();
        self.ubc.reset();
        self.sci.reset();
        self.bsc.reset();

        self.pc = self.read32(bus, 0x0000_0000);
        self.next_pc = self.pc +% 2;
        self.r[15] = self.read32(bus, 0x0000_0004);
    }

    pub fn step(self: *Sh2, bus: anytype) u32 {
        if (!self.next_op_in_delay_slot) {
            if (self.nmi_pending) {
                self.nmi_pending = false;
                self.takeException(bus, 11, 15);
                self.stepPeripheralsAndDma(bus, 5);
                return 5;
            }
            const ext_level = bus.interruptLevel();
            if (self.intc.highestPendingInterrupt(ext_level, &self.divu, &self.dmac, &self.frt, &self.wdt)) |pending| {
                if (pending.level > self.sr.imask) {
                    self.takeException(bus, pending.vector, pending.level);
                    self.stepPeripheralsAndDma(bus, 5);
                    return 5;
                }
            }
        }

        if (self.sleep) {
            self.stepPeripheralsAndDma(bus, 4);
            return 4;
        }

        const opcode = self.fetchOpcode(bus, self.pc);
        const curr_pc = self.pc;
        self.pc = self.next_pc;
        self.next_pc = self.next_pc +% 2;
        const in_delay_slot = self.next_op_in_delay_slot;
        self.next_op_in_delay_slot = false;

        const cycles = instructions.execute(self, bus, opcode, curr_pc, in_delay_slot);
        self.stepPeripheralsAndDma(bus, cycles);
        return cycles;
    }

    pub fn runCycles(self: *Sh2, bus: anytype, budget: u32) u32 {
        var ran: u32 = 0;
        while (ran < budget) {
            ran += self.step(bus);
        }
        return ran;
    }

    pub fn takeException(self: *Sh2, bus: anytype, vector: u8, new_imask: ?u4) void {
        self.sleep = false;
        self.r[15] -%= 4;
        self.write32(bus, self.r[15], self.sr.toU32());
        self.r[15] -%= 4;
        self.write32(bus, self.r[15], self.pc);
        if (new_imask) |mask| {
            self.sr.imask = mask;
        }
        const vec_addr = self.vbr +% (@as(u32, vector) << 2);
        self.pc = self.read32(bus, vec_addr);
        self.next_pc = self.pc +% 2;
        self.next_op_in_delay_slot = false;
    }

    fn stepPeripheralsAndDma(self: *Sh2, bus: anytype, cycles: u32) void {
        self.frt.tick(cycles);
        self.wdt.tick(cycles);
        var dma_bus = DmaBusView(@TypeOf(bus)){ .cpu = self, .bus = bus };
        if (self.dmac.isChannelActive(0, bus.dreq0())) {
            self.dmac.stepUnit(0, &dma_bus);
        }
        if (self.dmac.isChannelActive(1, bus.dreq1())) {
            self.dmac.stepUnit(1, &dma_bus);
        }
    }

    fn DmaBusView(comptime BusType: type) type {
        return struct {
            cpu: *Sh2,
            bus: BusType,

            pub fn dmaRead8(self: @This(), addr: u32) u8 {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    return self.cpu.cache.readDataArray8(addr);
                }
                if (addr >= 0xE000_0000) {
                    return self.cpu.readInternal8(addr);
                }
                return self.bus.readByte(addr & 0x1FFF_FFFF);
            }

            pub fn dmaRead16(self: @This(), addr: u32) u16 {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    return self.cpu.cache.readDataArray16(addr);
                }
                if (addr >= 0xE000_0000) {
                    return self.cpu.readInternal16(addr);
                }
                return self.bus.readWord(addr & 0x1FFF_FFFF);
            }

            pub fn dmaRead32(self: @This(), addr: u32) u32 {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    return self.cpu.cache.readDataArray32(addr);
                }
                if (addr >= 0xE000_0000) {
                    return self.cpu.readInternal32(addr);
                }
                return self.bus.readLong(addr & 0x1FFF_FFFF);
            }

            pub fn dmaWrite8(self: @This(), addr: u32, val: u8) void {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    self.cpu.cache.writeDataArray8(addr, val);
                    return;
                }
                if (addr >= 0xE000_0000) {
                    self.cpu.writeInternal8(addr, val);
                    return;
                }
                self.bus.writeByte(addr & 0x1FFF_FFFF, val);
            }

            pub fn dmaWrite16(self: @This(), addr: u32, val: u16) void {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    self.cpu.cache.writeDataArray16(addr, val);
                    return;
                }
                if (addr >= 0xE000_0000) {
                    self.cpu.writeInternal16(addr, val);
                    return;
                }
                self.bus.writeWord(addr & 0x1FFF_FFFF, val);
            }

            pub fn dmaWrite32(self: @This(), addr: u32, val: u32) void {
                if (addr >= 0xC000_0000 and addr < 0xE000_0000) {
                    self.cpu.cache.writeDataArray32(addr, val);
                    return;
                }
                if (addr >= 0xE000_0000) {
                    self.cpu.writeInternal32(addr, val);
                    return;
                }
                self.bus.writeLong(addr & 0x1FFF_FFFF, val);
            }
        };
    }

    fn fetchCacheLine(self: *Sh2, bus: anytype, addr: u32, is_instruction: bool) [16]u8 {
        const base = addr & 0x1FFF_FFF0;
        var line: [16]u8 = undefined;
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            const word = bus.readLong(base + i * 4);
            std.mem.writeInt(u32, line[i * 4 ..][0..4], word, .big);
        }
        self.cache.replaceLine(addr, line, is_instruction);
        return line;
    }

    pub fn fetchOpcode(self: *Sh2, bus: anytype, addr: u32) u16 {
        const area = addr >> 29;
        if (area == 0 and self.cache.ccr.cache_enabled) {
            if (self.cache.read16(addr)) |hit| return hit;
            if (!self.cache.ccr.disable_instruction_replacement) {
                const line = self.fetchCacheLine(bus, addr, true);
                const off: usize = @intCast(addr & 0xE);
                return std.mem.readInt(u16, line[off..][0..2], .big);
            }
        }
        return self.read16(bus, addr);
    }

    pub fn readPhysical8(self: *Sh2, bus: anytype, addr: u32) u8 {
        const area = addr >> 29;
        return switch (area) {
            0, 1 => bus.readByte(addr & 0x1FFF_FFFF),
            6 => self.cache.readDataArray8(addr),
            7 => self.readInternal8(addr),
            else => 0,
        };
    }

    pub fn writePhysical8(self: *Sh2, bus: anytype, addr: u32, value: u8) void {
        const area = addr >> 29;
        switch (area) {
            0, 1 => bus.writeByte(addr & 0x1FFF_FFFF, value),
            6 => self.cache.writeDataArray8(addr, value),
            7 => self.writeInternal8(addr, value),
            else => {},
        }
    }

    pub fn read8(self: *Sh2, bus: anytype, addr: u32) u8 {
        return switch (addr >> 29) {
            0 => {
                if (self.cache.ccr.cache_enabled) {
                    if (self.cache.read8(addr)) |hit| return hit;
                    if (!self.cache.ccr.disable_data_replacement) {
                        const line = self.fetchCacheLine(bus, addr, false);
                        return line[@intCast(addr & 0xF)];
                    }
                }
                return bus.readByte(addr & 0x1FFF_FFFF);
            },
            1 => bus.readByte(addr & 0x1FFF_FFFF),
            6 => self.cache.readDataArray8(addr),
            7 => self.readInternal8(addr),
            else => 0,
        };
    }

    pub fn read16(self: *Sh2, bus: anytype, addr: u32) u16 {
        return switch (addr >> 29) {
            0 => {
                if (self.cache.ccr.cache_enabled) {
                    if (self.cache.read16(addr)) |hit| return hit;
                    if (!self.cache.ccr.disable_data_replacement) {
                        const line = self.fetchCacheLine(bus, addr, false);
                        const off: usize = @intCast(addr & 0xE);
                        return std.mem.readInt(u16, line[off..][0..2], .big);
                    }
                }
                return bus.readWord(addr & 0x1FFF_FFFF);
            },
            1 => bus.readWord(addr & 0x1FFF_FFFF),
            6 => self.cache.readDataArray16(addr),
            7 => self.readInternal16(addr),
            else => 0,
        };
    }

    pub fn read32(self: *Sh2, bus: anytype, addr: u32) u32 {
        return switch (addr >> 29) {
            0 => {
                if (self.cache.ccr.cache_enabled) {
                    if (self.cache.read32(addr)) |hit| return hit;
                    if (!self.cache.ccr.disable_data_replacement) {
                        const line = self.fetchCacheLine(bus, addr, false);
                        const off: usize = @intCast(addr & 0xC);
                        return std.mem.readInt(u32, line[off..][0..4], .big);
                    }
                }
                return bus.readLong(addr & 0x1FFF_FFFF);
            },
            1 => bus.readLong(addr & 0x1FFF_FFFF),
            3 => self.cache.readAddressArray(addr),
            6 => self.cache.readDataArray32(addr),
            7 => self.readInternal32(addr),
            else => 0,
        };
    }

    pub fn write8(self: *Sh2, bus: anytype, addr: u32, value: u8) void {
        switch (addr >> 29) {
            0 => {
                self.cache.write8(addr, value);
                bus.writeByte(addr & 0x1FFF_FFFF, value);
            },
            1 => bus.writeByte(addr & 0x1FFF_FFFF, value),
            2 => self.cache.associativePurge(addr),
            6 => self.cache.writeDataArray8(addr, value),
            7 => self.writeInternal8(addr, value),
            else => {},
        }
    }

    pub fn write16(self: *Sh2, bus: anytype, addr: u32, value: u16) void {
        switch (addr >> 29) {
            0 => {
                self.cache.write16(addr, value);
                bus.writeWord(addr & 0x1FFF_FFFF, value);
            },
            1 => bus.writeWord(addr & 0x1FFF_FFFF, value),
            2 => self.cache.associativePurge(addr),
            6 => self.cache.writeDataArray16(addr, value),
            7 => self.writeInternal16(addr, value),
            else => {},
        }
    }

    pub fn write32(self: *Sh2, bus: anytype, addr: u32, value: u32) void {
        switch (addr >> 29) {
            0 => {
                self.cache.write32(addr, value);
                bus.writeLong(addr & 0x1FFF_FFFF, value);
            },
            1 => bus.writeLong(addr & 0x1FFF_FFFF, value),
            2 => self.cache.associativePurge(addr),
            3 => self.cache.writeAddressArray(addr, value),
            6 => self.cache.writeDataArray32(addr, value),
            7 => self.writeInternal32(addr, value),
            else => {},
        }
    }

    pub fn readInternal8(self: *Sh2, addr: u32) u8 {
        return switch (addr) {
            0xFFFF_FE00 => self.sci.smr,
            0xFFFF_FE01 => self.sci.brr,
            0xFFFF_FE02 => self.sci.scr,
            0xFFFF_FE03 => self.sci.tdr,
            0xFFFF_FE04 => self.sci.ssr,
            0xFFFF_FE05 => self.sci.rdr,
            0xFFFF_FE10...0xFFFF_FE19 => self.frt.read8(addr),
            0xFFFF_FE60...0xFFFF_FE69, 0xFFFF_FEE0...0xFFFF_FEE5 => {
                const word = self.readInternal16(addr & ~@as(u32, 1));
                return if ((addr & 1) == 0) @truncate(word >> 8) else @truncate(word);
            },
            0xFFFF_FE71 => self.dmac.ch[0].drcr,
            0xFFFF_FE72 => self.dmac.ch[1].drcr,
            0xFFFF_FE80...0xFFFF_FE83 => self.wdt.read8(addr),
            0xFFFF_FE91 => self.sbycr,
            0xFFFF_FE92 => self.cache.ccr.read(),
            else => {
                const shift: u5 = @intCast((3 - (addr & 3)) * 8);
                return @truncate(self.readInternal32(addr & ~@as(u32, 3)) >> shift);
            },
        };
    }

    pub fn readInternal16(self: *Sh2, addr: u32) u16 {
        const aligned = addr & ~@as(u32, 1);
        return switch (aligned) {
            0xFFFF_FE60 => self.intc.iprb,
            0xFFFF_FE62 => self.intc.vcra,
            0xFFFF_FE64 => self.intc.vcrb,
            0xFFFF_FE66 => self.intc.vcrc,
            0xFFFF_FE68 => self.intc.vcrd,
            0xFFFF_FE80 => (@as(u16, self.wdt.read8(0xFFFF_FE80)) << 8) | self.wdt.read8(0xFFFF_FE81),
            0xFFFF_FE82 => (@as(u16, self.wdt.read8(0xFFFF_FE82)) << 8) | self.wdt.read8(0xFFFF_FE83),
            0xFFFF_FEE0 => self.intc.icr,
            0xFFFF_FEE2 => self.intc.ipra,
            0xFFFF_FEE4 => self.intc.vcrwdt,
            0xFFFF_FF00...0xFFFF_FF1E => self.divu.read16(aligned),
            else => {
                const word = self.readInternal32(aligned & ~@as(u32, 3));
                return if ((aligned & 2) == 0) @truncate(word >> 16) else @truncate(word);
            },
        };
    }

    pub fn readInternal32(self: *Sh2, addr: u32) u32 {
        const aligned = addr & ~@as(u32, 3);
        return switch (aligned) {
            0xFFFF_FF00...0xFFFF_FF1C => self.divu.read32(aligned),
            0xFFFF_FF40 => self.ubc.bara,
            0xFFFF_FF44 => self.ubc.bamra,
            0xFFFF_FF48 => self.ubc.bbra,
            0xFFFF_FF60 => self.ubc.barb,
            0xFFFF_FF64 => self.ubc.bamrb,
            0xFFFF_FF68 => self.ubc.bbrb,
            0xFFFF_FF70 => self.ubc.bdrb,
            0xFFFF_FF74 => self.ubc.bdmrb,
            0xFFFF_FF78 => self.ubc.brcr,
            0xFFFF_FF80...0xFFFF_FFB0 => self.dmac.read32(aligned),
            0xFFFF_FFE0 => self.bsc.bcr1,
            0xFFFF_FFE4 => self.bsc.bcr2,
            0xFFFF_FFE8 => self.bsc.wcr,
            0xFFFF_FFEC => self.bsc.mcr,
            0xFFFF_FFF0 => self.bsc.rtcsr,
            0xFFFF_FFF4 => self.bsc.rtcnt,
            0xFFFF_FFF8 => self.bsc.rtcor,
            else => 0,
        };
    }

    pub fn writeInternal8(self: *Sh2, addr: u32, value: u8) void {
        switch (addr) {
            0xFFFF_FE00 => self.sci.smr = value,
            0xFFFF_FE01 => self.sci.brr = value,
            0xFFFF_FE02 => self.sci.scr = value,
            0xFFFF_FE03 => self.sci.tdr = value,
            0xFFFF_FE04 => self.sci.ssr = (self.sci.ssr & value & 0xC4) | (value & 0x06),
            0xFFFF_FE10...0xFFFF_FE19 => self.frt.write8(addr, value),
            0xFFFF_FE60...0xFFFF_FE69, 0xFFFF_FEE0...0xFFFF_FEE5 => {
                const aligned = addr & ~@as(u32, 1);
                var word = self.readInternal16(aligned);
                if ((addr & 1) == 0) {
                    word = (word & 0x00FF) | (@as(u16, value) << 8);
                } else {
                    word = (word & 0xFF00) | value;
                }
                self.writeInternal16(aligned, word);
            },
            0xFFFF_FE71 => self.dmac.ch[0].drcr = value,
            0xFFFF_FE72 => self.dmac.ch[1].drcr = value,
            0xFFFF_FE91 => self.sbycr = value,
            0xFFFF_FE92 => {
                if (self.cache.ccr.write(value)) {
                    self.cache.purge();
                }
            },
            0xFFFF_FF80...0xFFFF_FFB3 => {
                const aligned = addr & ~@as(u32, 3);
                const shift: u5 = @intCast((3 - (addr & 3)) * 8);
                const mask: u32 = ~(@as(u32, 0xFF) << shift);
                const merged = (self.readInternal32(aligned) & mask) | (@as(u32, value) << shift);
                self.writeInternal32(aligned, merged);
            },
            else => {},
        }
    }

    pub fn writeInternal16(self: *Sh2, addr: u32, value: u16) void {
        const aligned = addr & ~@as(u32, 1);
        switch (aligned) {
            0xFFFF_FE60 => self.intc.iprb = value,
            0xFFFF_FE62 => self.intc.vcra = value,
            0xFFFF_FE64 => self.intc.vcrb = value,
            0xFFFF_FE66 => self.intc.vcrc = value,
            0xFFFF_FE68 => self.intc.vcrd = value,
            0xFFFF_FE80, 0xFFFF_FE82 => self.wdt.write16(aligned, value),
            0xFFFF_FE92 => {
                if (self.cache.ccr.write(@truncate(value))) {
                    self.cache.purge();
                }
            },
            0xFFFF_FEE0 => self.intc.icr = value,
            0xFFFF_FEE2 => self.intc.ipra = value,
            0xFFFF_FEE4 => self.intc.vcrwdt = value,
            0xFFFF_FF00...0xFFFF_FF1E => self.divu.write16(aligned, value),
            0xFFFF_FF48 => self.ubc.bbra = value,
            0xFFFF_FF68 => self.ubc.bbrb = value,
            0xFFFF_FF78 => self.ubc.brcr = value,
            0xFFFF_FF40...0xFFFF_FF46, 0xFFFF_FF60...0xFFFF_FF66, 0xFFFF_FF70...0xFFFF_FF76, 0xFFFF_FF80...0xFFFF_FFB2, 0xFFFF_FFE0...0xFFFF_FFFA => {
                const laddr = aligned & ~@as(u32, 3);
                const cur = self.readInternal32(laddr);
                const merged = if ((aligned & 2) == 0)
                    (cur & 0x0000_FFFF) | (@as(u32, value) << 16)
                else
                    (cur & 0xFFFF_0000) | @as(u32, value);
                self.writeInternal32(laddr, merged);
            },
            else => {},
        }
    }

    pub fn writeInternal32(self: *Sh2, addr: u32, value: u32) void {
        const aligned = addr & ~@as(u32, 3);
        switch (aligned) {
            0xFFFF_FF00...0xFFFF_FF1C => self.divu.write32(aligned, value),
            0xFFFF_FF40 => self.ubc.bara = value,
            0xFFFF_FF44 => self.ubc.bamra = value,
            0xFFFF_FF48 => self.ubc.bbra = @truncate(value),
            0xFFFF_FF60 => self.ubc.barb = value,
            0xFFFF_FF64 => self.ubc.bamrb = value,
            0xFFFF_FF68 => self.ubc.bbrb = @truncate(value),
            0xFFFF_FF70 => self.ubc.bdrb = value,
            0xFFFF_FF74 => self.ubc.bdmrb = value,
            0xFFFF_FF78 => self.ubc.brcr = @truncate(value),
            0xFFFF_FF80...0xFFFF_FFB0 => self.dmac.write32(aligned, value),
            0xFFFF_FFE0 => self.bsc.bcr1 = value,
            0xFFFF_FFE4 => self.bsc.bcr2 = value,
            0xFFFF_FFE8 => self.bsc.wcr = value,
            0xFFFF_FFEC => self.bsc.mcr = value,
            0xFFFF_FFF0 => self.bsc.rtcsr = value,
            0xFFFF_FFF4 => self.bsc.rtcnt = value,
            0xFFFF_FFF8 => self.bsc.rtcor = value,
            else => {},
        }
    }
};
