//! Sega 32X expansion board: owns Master/Slave SH-2 CPUs, 256 KB SDRAM,
//! boot ROMs, system registers, 32X VDP, and PWM sound chip. Plugs into the
//! Genesis `Bus` via `ExpansionDevice`.

const std = @import("std");
const ExpansionDevice = @import("../bus/expansion.zig").ExpansionDevice;
const ExpansionAudio = @import("../audio/timing.zig").ExpansionAudio;
const Sh2 = @import("sh2/cpu.zig").Sh2;
const s32x_bios = @import("bios.zig");
const BiosSet = s32x_bios.BiosSet;
const s32x_clock = @import("clock.zig");
const Sh2Sync = s32x_clock.Sh2Sync;
const S32xVdp = @import("vdp.zig").S32xVdp;
const S32xPwm = @import("pwm.zig").S32xPwm;
const registers = @import("registers.zig");
const SystemRegisters = registers.SystemRegisters;
const WhichCpu = registers.WhichCpu;

pub const sdram_bytes: usize = 256 * 1024;

pub const S32xBoard = struct {
    allocator: std.mem.Allocator,
    master: Sh2,
    slave: Sh2,
    sdram: [sdram_bytes]u8,
    m68k_vectors: [s32x_bios.g_bios_size]u8,
    g_bios: [s32x_bios.g_bios_size]u8,
    m_bios: [s32x_bios.m_bios_size]u8,
    s_bios: [s32x_bios.s_bios_size]u8,
    rom: []const u8,
    regs: SystemRegisters,
    vdp: S32xVdp,
    pwm: S32xPwm,
    sync: Sh2Sync,
    pal_mode: bool,
    expansion_audio: ExpansionAudio = .{},

    pub fn create(allocator: std.mem.Allocator, bios: BiosSet, rom: []const u8, pal_mode: bool) !*S32xBoard {
        try bios.validate();
        const board = try allocator.create(S32xBoard);
        board.* = .{
            .allocator = allocator,
            .master = .{},
            .slave = .{},
            .sdram = @splat(0),
            .m68k_vectors = @splat(0),
            .g_bios = @splat(0),
            .m_bios = @splat(0),
            .s_bios = @splat(0),
            .rom = rom,
            .regs = .{},
            .vdp = .{ .pal_mode = pal_mode },
            .pwm = .{},
            .sync = .{},
            .pal_mode = pal_mode,
        };
        @memcpy(&board.g_bios, bios.g_bios);
        @memcpy(&board.m_bios, bios.m_bios);
        @memcpy(&board.s_bios, bios.s_bios);
        board.reset();
        return board;
    }

    pub fn destroy(self: *S32xBoard) void {
        const allocator = self.allocator;
        allocator.destroy(self);
    }

    pub fn clone(self: *const S32xBoard) !*S32xBoard {
        const copy = try self.allocator.create(S32xBoard);
        copy.* = self.*;
        return copy;
    }

    pub fn setRom(self: *S32xBoard, rom: []const u8) void {
        self.rom = rom;
    }

    pub fn setPalMode(self: *S32xBoard, pal_mode: bool) void {
        self.pal_mode = pal_mode;
        self.vdp.pal_mode = pal_mode;
    }

    pub fn reset(self: *S32xBoard) void {
        @memcpy(&self.m68k_vectors, &self.g_bios);
        self.sdram = @splat(0);
        self.regs.reset();
        self.vdp.reset(self.pal_mode);
        self.pwm.reset();
        self.sync.reset();
        self.resetSh2s();
    }

    fn resetSh2s(self: *S32xBoard) void {
        var master_bus = Sh2BusView{ .board = self, .which = .master };
        var slave_bus = Sh2BusView{ .board = self, .which = .slave };
        self.master.reset(&master_bus);
        self.slave.reset(&slave_bus);
    }

    pub const state_version: u16 = 1;

    pub fn writeState(self: *const S32xBoard, writer: anytype, comptime writeValue: anytype) !void {
        try writer.writeAll(&self.g_bios);
        try writer.writeAll(&self.m_bios);
        try writer.writeAll(&self.s_bios);
        try writer.writeAll(&self.m68k_vectors);
        try writer.writeAll(&self.sdram);
        try writeValue(writer, self.master);
        try writeValue(writer, self.slave);
        try writeValue(writer, self.regs);
        try writeValue(writer, self.vdp);
        try writeValue(writer, self.pwm.timer_interval);
        try writeValue(writer, self.pwm.dreq1_enabled);
        try writeValue(writer, self.pwm.r_out);
        try writeValue(writer, self.pwm.l_out);
        try writeValue(writer, self.pwm.cycle_register);
        try writeValue(writer, self.pwm.l_fifo);
        try writeValue(writer, self.pwm.r_fifo);
        try writeValue(writer, self.pwm.l_output);
        try writeValue(writer, self.pwm.r_output);
        try writeValue(writer, self.pwm.cycle_counter);
        try writeValue(writer, self.pwm.timer_counter);
        try writeValue(writer, self.pwm.dreq1);
        try writeValue(writer, self.pwm.sample_accum);
        try writeValue(writer, self.sync);
        try writeValue(writer, self.pal_mode);
    }

    pub fn readState(self: *S32xBoard, reader: anytype, comptime readInto: anytype) !void {
        try reader.readSliceAll(&self.g_bios);
        try reader.readSliceAll(&self.m_bios);
        try reader.readSliceAll(&self.s_bios);
        try reader.readSliceAll(&self.m68k_vectors);
        try reader.readSliceAll(&self.sdram);
        try readInto(reader, &self.master);
        try readInto(reader, &self.slave);
        try readInto(reader, &self.regs);
        try readInto(reader, &self.vdp);
        try readInto(reader, &self.pwm.timer_interval);
        try readInto(reader, &self.pwm.dreq1_enabled);
        try readInto(reader, &self.pwm.r_out);
        try readInto(reader, &self.pwm.l_out);
        try readInto(reader, &self.pwm.cycle_register);
        try readInto(reader, &self.pwm.l_fifo);
        try readInto(reader, &self.pwm.r_fifo);
        try readInto(reader, &self.pwm.l_output);
        try readInto(reader, &self.pwm.r_output);
        try readInto(reader, &self.pwm.cycle_counter);
        try readInto(reader, &self.pwm.timer_counter);
        try readInto(reader, &self.pwm.dreq1);
        try readInto(reader, &self.pwm.sample_accum);
        try readInto(reader, &self.sync);
        try readInto(reader, &self.pal_mode);

        // Clear transient audio frame buffer and sanitize untrusted FIFO indices.
        self.pwm.frames = @splat(.{ 0, 0 });
        self.pwm.frame_count = 0;
        self.pwm.l_fifo.head %= 3;
        self.pwm.l_fifo.len = @min(self.pwm.l_fifo.len, 3);
        self.pwm.r_fifo.head %= 3;
        self.pwm.r_fifo.len = @min(self.pwm.r_fifo.len, 3);
    }

    pub fn device(self: *S32xBoard) ExpansionDevice {
        return ExpansionDevice.bind(S32xBoard, self);
    }

    inline fn readBeU16(buf: []const u8, addr: u32) u16 {
        const i: usize = @intCast(addr);
        return (@as(u16, buf[i]) << 8) | buf[i + 1];
    }

    inline fn wordToByte(addr: u32, word: u16) u8 {
        return if ((addr & 1) == 0) @truncate(word >> 8) else @truncate(word);
    }

    inline fn readRomByte(self: *const S32xBoard, offset: u32) u8 {
        const idx: usize = @intCast(offset);
        return if (idx < self.rom.len) self.rom[idx] else 0xFF;
    }

    inline fn readRomWord(self: *const S32xBoard, offset: u32) u16 {
        const hi = self.readRomByte(offset);
        const lo = self.readRomByte(offset + 1);
        return (@as(u16, hi) << 8) | lo;
    }

    inline fn readRomLong(self: *const S32xBoard, offset: u32) u32 {
        const hi = self.readRomWord(offset);
        const lo = self.readRomWord(offset + 2);
        return (@as(u32, hi) << 16) | lo;
    }

    pub fn read8(self: *S32xBoard, address: u32) ?u8 {
        const addr = address & 0xFF_FFFF;
        if (addr <= 0x00_00FF) {
            if (!self.regs.adapter_enabled) return null;
            return self.m68k_vectors[addr];
        }
        if (addr >= 0x84_0000 and addr <= 0x87_FFFF) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFF;
            return self.vdp.readFb8(addr & 0x1_FFFF);
        }
        if (addr >= 0x88_0000 and addr <= 0x8F_FFFF) {
            return self.readRomByte(addr & 0x7_FFFF);
        }
        if (addr >= 0x90_0000 and addr <= 0x9F_FFFF) {
            const rom_addr = (@as(u32, self.regs.m68k_rom_bank) << 20) | (addr & 0xF_FFFF);
            return self.readRomByte(rom_addr);
        }
        if (addr >= 0xA1_30EC and addr <= 0xA1_30EF) {
            return "MARS"[@intCast(addr & 3)];
        }
        if (addr >= 0xA1_5100 and addr <= 0xA1_512F) {
            self.flush();
            return wordToByte(addr, self.regs.m68kRead16(addr & ~@as(u32, 1)));
        }
        if (addr >= 0xA1_5130 and addr <= 0xA1_513F) {
            self.flush();
            return wordToByte(addr, self.pwm.read(addr & ~@as(u32, 1)));
        }
        if (addr >= 0xA1_5180 and addr <= 0xA1_518F) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFF;
            return wordToByte(addr, self.vdp.readRegister(addr & ~@as(u32, 1)));
        }
        if (addr >= 0xA1_5200 and addr <= 0xA1_53FF) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFF;
            return self.vdp.readCram8(addr - 0xA1_5200);
        }
        return null;
    }

    pub fn read16(self: *S32xBoard, address: u32) ?u16 {
        const addr = address & 0xFF_FFFF;
        if (addr <= 0x00_00FF) {
            if (!self.regs.adapter_enabled) return null;
            return readBeU16(&self.m68k_vectors, addr & 0xFE);
        }
        if (addr >= 0x84_0000 and addr <= 0x87_FFFF) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFFFF;
            return self.vdp.readFb16(@truncate((addr >> 1) & 0xFFFF));
        }
        if (addr >= 0x88_0000 and addr <= 0x8F_FFFF) {
            return self.readRomWord(addr & 0x7_FFFE);
        }
        if (addr >= 0x90_0000 and addr <= 0x9F_FFFF) {
            const rom_addr = (@as(u32, self.regs.m68k_rom_bank) << 20) | (addr & 0xF_FFFE);
            return self.readRomWord(rom_addr);
        }
        if (addr >= 0xA1_30EC and addr <= 0xA1_30EF) {
            return if ((addr & 2) == 0) 0x4D41 else 0x5253;
        }
        if (addr >= 0xA1_5100 and addr <= 0xA1_512F) {
            self.flush();
            return self.regs.m68kRead16(addr & ~@as(u32, 1));
        }
        if (addr >= 0xA1_5130 and addr <= 0xA1_513F) {
            self.flush();
            return self.pwm.read(addr & ~@as(u32, 1));
        }
        if (addr >= 0xA1_5180 and addr <= 0xA1_518F) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFFFF;
            return self.vdp.readRegister(addr & ~@as(u32, 1));
        }
        if (addr >= 0xA1_5200 and addr <= 0xA1_53FF) {
            self.flush();
            if (self.regs.vdp_access_sh2) return 0xFFFF;
            return self.vdp.readCram16((addr - 0xA1_5200) & ~@as(u32, 1));
        }
        return null;
    }

    pub fn write8(self: *S32xBoard, address: u32, value: u8) bool {
        const addr = address & 0xFF_FFFF;
        if (addr <= 0x00_00FF) {
            if (!self.regs.adapter_enabled) return false;
            if (addr >= 0x70 and addr <= 0x73) {
                self.m68k_vectors[addr] = value;
            }
            return true;
        }
        if (addr >= 0x84_0000 and addr <= 0x87_FFFF) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                self.vdp.writeFb8(addr & 0x1_FFFF, value);
            }
            return true;
        }
        if (addr >= 0xA1_5100 and addr <= 0xA1_512F) {
            self.flush();
            if (self.regs.m68kWrite8(addr, value)) {
                self.resetSh2s();
            }
            return true;
        }
        if (addr >= 0xA1_5130 and addr <= 0xA1_513F) {
            self.flush();
            const aligned = addr & ~@as(u32, 1);
            var word = self.pwm.read(aligned);
            if ((addr & 1) == 0) {
                word = (word & 0x00FF) | (@as(u16, value) << 8);
            } else {
                word = (word & 0xFF00) | value;
            }
            self.pwm.m68kWrite(aligned, word);
            return true;
        }
        if (addr >= 0xA1_5180 and addr <= 0xA1_518F) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                const aligned = addr & ~@as(u32, 1);
                var word = self.vdp.readRegister(aligned);
                if ((addr & 1) == 0) {
                    word = (word & 0x00FF) | (@as(u16, value) << 8);
                } else {
                    word = (word & 0xFF00) | value;
                }
                self.vdp.writeRegister(aligned, word);
            }
            return true;
        }
        if (addr >= 0xA1_5200 and addr <= 0xA1_53FF) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                self.vdp.writeCram8(addr - 0xA1_5200, value);
            }
            return true;
        }
        return false;
    }

    pub fn write16(self: *S32xBoard, address: u32, value: u16) bool {
        const addr = address & 0xFF_FFFF;
        if (addr <= 0x00_00FF) {
            if (!self.regs.adapter_enabled) return false;
            if (addr >= 0x70 and addr <= 0x72) {
                const aligned: usize = @intCast(addr & 0xFE);
                self.m68k_vectors[aligned] = @truncate(value >> 8);
                self.m68k_vectors[aligned + 1] = @truncate(value);
            }
            return true;
        }
        if (addr >= 0x84_0000 and addr <= 0x87_FFFF) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                const overwrite = addr >= 0x86_0000;
                self.vdp.writeFb16(@truncate((addr >> 1) & 0xFFFF), value, overwrite);
            }
            return true;
        }
        if (addr >= 0xA1_5100 and addr <= 0xA1_512F) {
            self.flush();
            if (self.regs.m68kWrite16(addr & ~@as(u32, 1), value)) {
                self.resetSh2s();
            }
            return true;
        }
        if (addr >= 0xA1_5130 and addr <= 0xA1_513F) {
            self.flush();
            self.pwm.m68kWrite(addr & ~@as(u32, 1), value);
            return true;
        }
        if (addr >= 0xA1_5180 and addr <= 0xA1_518F) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                self.vdp.writeRegister(addr & ~@as(u32, 1), value);
            }
            return true;
        }
        if (addr >= 0xA1_5200 and addr <= 0xA1_53FF) {
            self.flush();
            if (!self.regs.vdp_access_sh2) {
                self.vdp.writeCram16((addr - 0xA1_5200) & ~@as(u32, 1), value);
            }
            return true;
        }
        return false;
    }

    pub fn stepMaster(self: *S32xBoard, master_cycles: u32) void {
        _ = self.sync.addMaster(master_cycles);
    }

    pub fn flush(self: *S32xBoard) void {
        var master_bus = Sh2BusView{ .board = self, .which = .master };
        var slave_bus = Sh2BusView{ .board = self, .which = .slave };

        while (self.sync.credit > 0) {
            const slice: u32 = @intCast(@min(self.sync.credit, 32));
            self.sync.consume(slice);
            if (!self.regs.reset_sh2) {
                _ = self.master.runCycles(&master_bus, slice);
                _ = self.slave.runCycles(&slave_bus, slice);
            }
            if (self.pwm.tick(slice, self.pal_mode)) {
                self.regs.notifyPwmTimer();
            }
        }
    }

    pub fn notifyVBlankStart(self: *S32xBoard) void {
        self.flush();
        self.vdp.notifyVBlankStart();
        self.regs.notifyVBlankStart();
    }

    pub fn notifyVBlankEnd(self: *S32xBoard) void {
        self.flush();
        self.vdp.notifyVBlankEnd();
        self.regs.notifyVBlankEnd();
    }

    pub fn notifyHBlankStart(self: *S32xBoard, line: u16, visible_lines: u16) void {
        self.flush();
        if (self.vdp.notifyHBlankStart(line, visible_lines)) {
            self.regs.notifyHInterrupt();
        }
    }

    pub fn notifyHBlankEnd(self: *S32xBoard) void {
        self.flush();
        self.vdp.notifyHBlankEnd();
    }

    pub fn compositeScanline(
        self: *const S32xBoard,
        line: u16,
        gen_pixels: []u32,
        gen_is_backdrop: []const bool,
        screen_width: u16,
    ) void {
        self.vdp.compositeScanline(line, gen_pixels, gen_is_backdrop, screen_width);
    }

    pub fn takeExpansionAudio(self: *S32xBoard) *const ExpansionAudio {
        self.expansion_audio = .{
            .pwm = self.pwm.takeFrames(),
        };
        return &self.expansion_audio;
    }

    const Sh2BusView = struct {
        board: *S32xBoard,
        which: WhichCpu,

        pub fn dreq0(self: *const Sh2BusView) bool {
            return self.board.regs.dma_active and !self.board.regs.fifo.sh2IsEmpty();
        }

        pub fn dreq1(self: *const Sh2BusView) bool {
            return self.board.pwm.dreq1Active();
        }

        pub fn interruptLevel(self: *const Sh2BusView) u4 {
            return switch (self.which) {
                .master => self.board.regs.master_irq.current_level,
                .slave => self.board.regs.slave_irq.current_level,
            };
        }

        pub fn readByte(self: *Sh2BusView, addr: u32) u8 {
            const b = self.board;
            if (addr < 0x0000_4000) {
                return switch (self.which) {
                    .master => b.m_bios[addr & (s32x_bios.m_bios_size - 1)],
                    .slave => b.s_bios[addr & (s32x_bios.s_bios_size - 1)],
                };
            }
            if (addr >= 0x0000_4000 and addr < 0x0000_4030) {
                return wordToByte(addr, b.regs.sh2Read16(addr & ~@as(u32, 1), self.which, &b.vdp));
            }
            if (addr >= 0x0000_4030 and addr < 0x0000_4040) {
                return wordToByte(addr, b.pwm.read(addr & ~@as(u32, 1)));
            }
            if (addr >= 0x0000_4100 and addr < 0x0000_4110) {
                if (!b.regs.vdp_access_sh2) return 0xFF;
                return wordToByte(addr, b.vdp.readRegister(addr & ~@as(u32, 1)));
            }
            if (addr >= 0x0000_4200 and addr < 0x0000_4400) {
                if (!b.regs.vdp_access_sh2) return 0xFF;
                return b.vdp.readCram8(addr - 0x0000_4200);
            }
            if (addr >= 0x0200_0000 and addr < 0x0240_0000) {
                return b.readRomByte(addr & 0x3F_FFFF);
            }
            if (addr >= 0x0400_0000 and addr < 0x0404_0000) {
                if (!b.regs.vdp_access_sh2) return 0xFF;
                return b.vdp.readFb8(addr & 0x1_FFFF);
            }
            if (addr >= 0x0600_0000 and addr < 0x0800_0000) {
                return b.sdram[addr & (sdram_bytes - 1)];
            }
            return 0;
        }

        pub fn readWord(self: *Sh2BusView, addr: u32) u16 {
            const b = self.board;
            if (addr < 0x0000_4000) {
                return switch (self.which) {
                    .master => readBeU16(&b.m_bios, addr & @as(u32, s32x_bios.m_bios_size - 2)),
                    .slave => readBeU16(&b.s_bios, addr & @as(u32, s32x_bios.s_bios_size - 2)),
                };
            }
            if (addr >= 0x0000_4000 and addr < 0x0000_4030) {
                return b.regs.sh2Read16(addr & ~@as(u32, 1), self.which, &b.vdp);
            }
            if (addr >= 0x0000_4030 and addr < 0x0000_4040) {
                return b.pwm.read(addr & ~@as(u32, 1));
            }
            if (addr >= 0x0000_4100 and addr < 0x0000_4110) {
                if (!b.regs.vdp_access_sh2) return 0xFFFF;
                return b.vdp.readRegister(addr & ~@as(u32, 1));
            }
            if (addr >= 0x0000_4200 and addr < 0x0000_4400) {
                if (!b.regs.vdp_access_sh2) return 0xFFFF;
                return b.vdp.readCram16((addr - 0x0000_4200) & ~@as(u32, 1));
            }
            if (addr >= 0x0200_0000 and addr < 0x0240_0000) {
                return b.readRomWord(addr & 0x3F_FFFE);
            }
            if (addr >= 0x0400_0000 and addr < 0x0404_0000) {
                if (!b.regs.vdp_access_sh2) return 0xFFFF;
                return b.vdp.readFb16(@truncate((addr >> 1) & 0xFFFF));
            }
            if (addr >= 0x0600_0000 and addr < 0x0800_0000) {
                return readBeU16(&b.sdram, addr & @as(u32, sdram_bytes - 2));
            }
            return 0;
        }

        pub fn readLong(self: *Sh2BusView, addr: u32) u32 {
            const hi = self.readWord(addr);
            const lo = self.readWord(addr +% 2);
            return (@as(u32, hi) << 16) | lo;
        }

        pub fn writeByte(self: *Sh2BusView, addr: u32, value: u8) void {
            const b = self.board;
            if (addr >= 0x0000_4000 and addr < 0x0000_4030) {
                b.regs.sh2Write8(addr, value, self.which, &b.vdp);
                return;
            }
            if (addr >= 0x0000_4030 and addr < 0x0000_4040) {
                const aligned = addr & ~@as(u32, 1);
                var word = b.pwm.read(aligned);
                if ((addr & 1) == 0) {
                    word = (word & 0x00FF) | (@as(u16, value) << 8);
                } else {
                    word = (word & 0xFF00) | value;
                }
                b.pwm.sh2Write(aligned, word);
                return;
            }
            if (addr >= 0x0000_4100 and addr < 0x0000_4110) {
                if (!b.regs.vdp_access_sh2) return;
                const aligned = addr & ~@as(u32, 1);
                var word = b.vdp.readRegister(aligned);
                if ((addr & 1) == 0) {
                    word = (word & 0x00FF) | (@as(u16, value) << 8);
                } else {
                    word = (word & 0xFF00) | value;
                }
                b.vdp.writeRegister(aligned, word);
                return;
            }
            if (addr >= 0x0000_4200 and addr < 0x0000_4400) {
                if (!b.regs.vdp_access_sh2) return;
                b.vdp.writeCram8(addr - 0x0000_4200, value);
                return;
            }
            if (addr >= 0x0400_0000 and addr < 0x0404_0000) {
                if (!b.regs.vdp_access_sh2) return;
                b.vdp.writeFb8(addr & 0x1_FFFF, value);
                return;
            }
            if (addr >= 0x0600_0000 and addr < 0x0800_0000) {
                b.sdram[addr & (sdram_bytes - 1)] = value;
            }
        }

        pub fn writeWord(self: *Sh2BusView, addr: u32, value: u16) void {
            const b = self.board;
            if (addr >= 0x0000_4000 and addr < 0x0000_4030) {
                b.regs.sh2Write16(addr & ~@as(u32, 1), value, self.which, &b.vdp);
                return;
            }
            if (addr >= 0x0000_4030 and addr < 0x0000_4040) {
                b.pwm.sh2Write(addr & ~@as(u32, 1), value);
                return;
            }
            if (addr >= 0x0000_4100 and addr < 0x0000_4110) {
                if (!b.regs.vdp_access_sh2) return;
                b.vdp.writeRegister(addr & ~@as(u32, 1), value);
                return;
            }
            if (addr >= 0x0000_4200 and addr < 0x0000_4400) {
                if (!b.regs.vdp_access_sh2) return;
                b.vdp.writeCram16((addr - 0x0000_4200) & ~@as(u32, 1), value);
                return;
            }
            if (addr >= 0x0400_0000 and addr < 0x0404_0000) {
                if (!b.regs.vdp_access_sh2) return;
                const overwrite = addr >= 0x0402_0000;
                b.vdp.writeFb16(@truncate((addr >> 1) & 0xFFFF), value, overwrite);
                return;
            }
            if (addr >= 0x0600_0000 and addr < 0x0800_0000) {
                const idx: usize = @intCast(addr & @as(u32, sdram_bytes - 2));
                b.sdram[idx] = @truncate(value >> 8);
                b.sdram[idx + 1] = @truncate(value);
            }
        }

        pub fn writeLong(self: *Sh2BusView, addr: u32, value: u32) void {
            self.writeWord(addr, @truncate(value >> 16));
            self.writeWord(addr +% 2, @truncate(value));
        }
    };
};

test "32x board mars id, rom banking, aden vector overlay, and sh2 sdram execution" {
    const t = std.testing;
    var g: [s32x_bios.g_bios_size]u8 = @splat(0);
    var m: [s32x_bios.m_bios_size]u8 = @splat(0);
    var s: [s32x_bios.s_bios_size]u8 = @splat(0);

    // Master SH-2 reset PC = 0x06000000, SP = 0x06040000.
    std.mem.writeInt(u32, m[0..4], 0x0600_0000, .big);
    std.mem.writeInt(u32, m[4..8], 0x0604_0000, .big);
    std.mem.writeInt(u32, s[0..4], 0x0600_0100, .big);
    std.mem.writeInt(u32, s[4..8], 0x0604_0000, .big);
    g[0x00] = 0x12;
    g[0x01] = 0x34;

    var rom: [0x20_0004]u8 = @splat(0);
    rom[0x10_0000] = 0xAA;
    rom[0x20_0000] = 0xBB;

    const board = try S32xBoard.create(t.allocator, .{ .g_bios = &g, .m_bios = &m, .s_bios = &s }, &rom, false);
    defer board.destroy();

    // MARS ID at 0xA130EC..0xA130EF.
    try t.expectEqual(@as(?u16, 0x4D41), board.read16(0xA1_30EC));
    try t.expectEqual(@as(?u16, 0x5253), board.read16(0xA1_30EE));

    // ROM bank switching at 0x900000.
    try t.expect(board.write16(0xA1_5104, 1));
    try t.expectEqual(@as(?u8, 0xAA), board.read8(0x90_0000));
    try t.expect(board.write16(0xA1_5104, 2));
    try t.expectEqual(@as(?u8, 0xBB), board.read8(0x90_0000));

    // Before ADEN=1, 0x000000..0x0000FF is unclaimed (null).
    try t.expectEqual(@as(?u16, null), board.read16(0x00_0000));

    // Put a simple SH-2 program in SDRAM: MOV #0x55, R0; BRA -2; NOP
    board.sdram[0] = 0xE0;
    board.sdram[1] = 0x55;
    board.sdram[2] = 0xAF;
    board.sdram[3] = 0xFE;
    board.sdram[4] = 0x00;
    board.sdram[5] = 0x09;

    // Enable ADEN and release SH-2 reset.
    try t.expect(board.write16(0xA1_5100, 0x0003));
    try t.expectEqual(@as(?u16, 0x1234), board.read16(0x00_0000));
    try t.expect(board.write16(0x00_0070, 0xDEAD));
    try t.expectEqual(@as(?u16, 0xDEAD), board.read16(0x00_0070));

    board.stepMaster(700);
    board.flush();
    try t.expectEqual(@as(u32, 0x55), board.master.r[0]);
}
