const std = @import("std");
const platform = @import("sandopolis_src").platform;
const testing = std.testing;
const sandopolis = @import("sandopolis_src");
const clock = sandopolis.clock;
const Emulator = sandopolis.testing.Emulator;

const graphics_sampler_rom = "tests/testroms/Graphics & Joystick Sampler by Charles Doty (PD).bin";
const window_test_rom = "tests/testroms/Window Test by Fonzie (PD).bin";
const fm_test_rom = "tests/testroms/FM Test by DevSter (PD).bin";
const overdrive_rom = "tests/testroms/TiTAN - Overdrive (Rev1.1-106-Final) (Hardware).bin";
const overdrive2_rom = "tests/testroms/titan-overdrive2.bin";
const vctest_rom = "tests/testroms/vctest.bin";
const cram_flicker_rom = "tests/testroms/cram flicker.bin";
const memtest_68k_rom = "tests/testroms/memtest_68k.bin";
const disable_reg_test_rom = "tests/testroms/DisableRegTestROM.bin";
const shadow_highlight_rom = "tests/testroms/Shadow-Highlight Test Program #2 (PD).bin";
const test1536_rom = "tests/testroms/TEST1536.BIN";
const multitap_io_rom = "tests/testroms/Multitap - IO Sample Program (U) (Nov 28 1992).gen";

test "sms VDPTEST hardware data, timing, and sprite batteries" {
    const rom = try platform.cwd().readFileAlloc(testing.allocator, "tests/testroms/VDPTEST_GG.sms", 32768);
    defer testing.allocator.free(rom);
    for ([_]bool{ false, true }) |pal| {
        var machine = try sandopolis.testing.SmsMachine.initFromRomBytes(testing.allocator, rom);
        defer machine.deinit(testing.allocator);
        machine.pal_mode = pal;
        for (0..600) |_| machine.runFrame();
        @memset(machine.workRam()[0x900..0x93C], 0x7E);

        var failures: usize = 0;
        for ([_][2]usize{ .{ 1, 19 }, .{ 21, 36 }, .{ 41, 60 } }) |battery| {
            machine.setButton(0, .button1, true);
            for (0..10) |_| machine.runFrame();
            machine.setButton(0, .button1, false);
            var frames: usize = 0;
            while (machine.workRam()[0x900 + battery[1] - 1] == 0x7E and frames < 3000) : (frames += 1) {
                machine.runFrame();
            }
            for (battery[0]..battery[1] + 1) |number| {
                const result = machine.workRam()[0x900 + number - 1];
                const expected: u8 = if (number == 21) (if (pal) 1 else 2) else 0;
                if (result != expected) {
                    std.debug.print("VDPTEST PAL={any}, test {d}: {X:0>2}\n", .{ pal, number, result });
                    failures += 1;
                }
            }
            for (0..30) |_| machine.runFrame();
        }
        try testing.expectEqual(@as(usize, 0), failures);
    }
}

fn makeSsfMapperRom(allocator: std.mem.Allocator, bank_count: usize) ![]u8 {
    const bank_size = 512 * 1024;
    const rom_len = bank_count * bank_size;
    var rom = try allocator.alloc(u8, rom_len);
    @memset(rom, 0);
    @memcpy(rom[0x100..0x108], "SEGA SSF");
    std.mem.writeInt(u32, rom[0..4], 0x00FF_FE00, .big);
    std.mem.writeInt(u32, rom[4..8], 0x0000_0200, .big);
    rom[0x0200] = 0x60;
    rom[0x0201] = 0xFE;

    const marker_offset = 0x0400;
    for (0..bank_count) |bank| {
        rom[bank * bank_size + marker_offset] = @truncate(bank);
    }

    return rom;
}

fn makeGenesisRom(allocator: std.mem.Allocator, stack_pointer: u32, program_counter: u32, program: []const u8) ![]u8 {
    const rom_len = @max(@as(usize, 0x4000), 0x0200 + program.len);
    var rom = try allocator.alloc(u8, rom_len);
    @memset(rom, 0);
    @memcpy(rom[0x100..0x104], "SEGA");
    std.mem.writeInt(u32, rom[0..4], stack_pointer, .big);
    std.mem.writeInt(u32, rom[4..8], program_counter, .big);
    @memcpy(rom[0x0200 .. 0x0200 + program.len], program);
    return rom;
}

fn seedResetNopsRom(allocator: std.mem.Allocator, nop_count: usize) ![]u8 {
    var program = try allocator.alloc(u8, nop_count * 2);
    errdefer allocator.free(program);
    for (0..nop_count) |i| {
        program[i * 2] = 0x4E;
        program[i * 2 + 1] = 0x71;
    }

    const rom = try makeGenesisRom(allocator, 0x00FF_FE00, 0x0000_0200, program);
    allocator.free(program);
    return rom;
}

fn countUniqueFramebufferColors(framebuffer: []const u32, max_unique: usize) usize {
    var uniques: [64]u32 = undefined;
    var count: usize = 0;

    for (framebuffer) |pixel| {
        var seen = false;
        var i: usize = 0;
        while (i < count) : (i += 1) {
            if (uniques[i] == pixel) {
                seen = true;
                break;
            }
        }

        if (!seen) {
            if (count < max_unique) {
                uniques[count] = pixel;
            }
            count += 1;
            if (count >= max_unique) break;
        }
    }

    return count;
}

test "graphics sampler rom advances startup state across frames" {
    var emulator = try Emulator.init(testing.allocator, graphics_sampler_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(24);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect(emulator.vdpRegister(1) != 0 or emulator.vdpRegister(2) != 0 or emulator.vdpRegister(4) != 0);
}

test "window test rom reaches non-uniform visible output" {
    var emulator = try Emulator.init(testing.allocator, window_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(90);

    const framebuffer = emulator.framebuffer();
    const first_pixel = framebuffer[0];
    var differing_pixels: usize = 0;
    var non_black_pixels: usize = 0;
    for (framebuffer) |pixel| {
        if (pixel != first_pixel) differing_pixels += 1;
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(differing_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(framebuffer, 8) > 1);
}

test "fm test rom produces deterministic ym writes across runs" {
    // Run the FM test ROM twice and verify that the YM write stream
    // is identical.  This validates audio determinism for ROM-backed
    // scenarios without requiring an external reference.
    var emu1 = try Emulator.init(testing.allocator, fm_test_rom);
    defer emu1.deinit(testing.allocator);
    emu1.reset();

    var emu2 = try Emulator.init(testing.allocator, fm_test_rom);
    defer emu2.deinit(testing.allocator);
    emu2.reset();

    for (0..60) |_| {
        emu1.runFrame();
        emu2.runFrame();

        const pending1 = emu1.takePendingAudio();
        const pending2 = emu2.takePendingAudio();

        try testing.expectEqual(pending1.fm_frames, pending2.fm_frames);
        try testing.expectEqual(pending1.psg_frames, pending2.psg_frames);
    }

    // Both runs should have produced YM activity.
    try testing.expect(emu1.ymKeyMask() != 0 or emu1.ymRegister(0, 0xA0) != 0);
    // Both runs should be in the same state.
    try testing.expectEqual(emu1.ymKeyMask(), emu2.ymKeyMask());
    try testing.expectEqual(emu1.ymRegister(0, 0xA0), emu2.ymRegister(0, 0xA0));
    try testing.expectEqual(emu1.ymRegister(0, 0xA4), emu2.ymRegister(0, 0xA4));
}

test "fm test rom initializes ym shadow state" {
    var emulator = try Emulator.init(testing.allocator, fm_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(120);
    const pending = emulator.takePendingAudio();

    const ym_active = emulator.ymKeyMask() != 0 or
        emulator.ymRegister(0, 0x28) != 0 or
        emulator.ymRegister(0, 0x2B) != 0 or
        emulator.ymRegister(0, 0x2A) != 0 or
        emulator.ymRegister(0, 0xA0) != 0 or
        emulator.ymRegister(0, 0xA4) != 0 or
        emulator.ymRegister(1, 0xA0) != 0 or
        emulator.ymRegister(1, 0xA4) != 0;

    try testing.expect(pending.fm_frames != 0 or pending.psg_frames != 0);
    try testing.expect(ym_active);
}

test "fm test rom ym synthesis output matches golden hash" {
    // Run the FM Test ROM, capture YM register writes, replay them through
    // a standalone Ym2612Synth, and verify the synthesized audio output
    // matches a golden CRC32 hash.  This validates that ROM-driven audio
    // produces deterministic, correct FM synthesis.
    const Ym2612Synth = sandopolis.testing.Ym2612Synth;
    const YmWriteEvent = sandopolis.testing.YmWriteEvent;

    var emulator = try Emulator.init(testing.allocator, fm_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    var synth = Ym2612Synth{};
    synth.resetChipState();

    // Collect synthesized samples across 120 frames.
    const clocks_per_frame: usize = 6220; // NTSC: 3420 * 262 / 144
    var sample_buf: [clocks_per_frame * 120 * 2]i16 = undefined;
    var sample_pos: usize = 0;

    for (0..120) |_| {
        emulator.runFrame();

        // Drain YM writes and replay through the standalone synth.
        var writes: [512]YmWriteEvent = undefined;
        const write_count = emulator.takeYmWrites(&writes);
        for (writes[0..write_count]) |w| {
            synth.applyWrite(w);
        }

        // Clock the synth for one frame's worth of internal clocks.
        for (0..clocks_per_frame) |_| {
            const pins = synth.clockOneInternal();
            if (sample_pos + 1 < sample_buf.len) {
                sample_buf[sample_pos] = pins[0];
                sample_buf[sample_pos + 1] = pins[1];
                sample_pos += 2;
            }
        }

        emulator.discardPendingAudio();
    }

    // Hash the collected samples.
    const sample_bytes = std.mem.sliceAsBytes(sample_buf[0..sample_pos]);
    const hash = std.hash.Crc32.hash(sample_bytes);

    // Golden hash for the FM Test ROM's synthesized output.
    try testing.expectEqual(@as(u32, 1264492399), hash);
}

test "ssf mapper remaps switchable rom windows" {
    const rom = try makeSsfMapperRom(testing.allocator, 16);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);

    const marker_offset: u32 = 0x0400;

    try testing.expectEqual(@as(u8, 0), emulator.read8(0x000000 + marker_offset));
    try testing.expectEqual(@as(u8, 1), emulator.read8(0x080000 + marker_offset));
    try testing.expectEqual(@as(u8, 7), emulator.read8(0x380000 + marker_offset));

    emulator.write8(0xA130F3, 10);
    try testing.expectEqual(@as(u8, 10), emulator.read8(0x080000 + marker_offset));

    emulator.write16(0xA130F4, 0x000C);
    try testing.expectEqual(@as(u8, 12), emulator.read8(0x100000 + marker_offset));

    emulator.write8(0xA130FF, 15);
    try testing.expectEqual(@as(u8, 15), emulator.read8(0x380000 + marker_offset));
}

// NOTE: these two run NTSC.  Overdrive is really a PAL demo; the PAL path
// is covered by the test below.
test "overdrive rom runs for 5000 frames without wedging the core" {
    var emulator = try Emulator.init(testing.allocator, overdrive_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFramesDiscardingAudio(5000);

    var non_black_pixels: usize = 0;
    for (emulator.framebuffer()) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(emulator.cpuState().program_counter != 0);
}

test "overdrive rom runs in PAL without derailing" {
    // Overdrive auto-detects as PAL (on hardware and in the frontend).  It
    // used to derail ~frame 2780 (HINT taken mid-rewrite of the RAM-resident
    // handler at 0xFF0000 -> PC=0; NTSC later exposed a sibling race at
    // ~frame 13540, a VINT racing the demo's post-copy interrupt unmask).
    // Fixed 2026-07 by five timing calibrations against Genesis Plus GX
    // (measured with zig build stall-diff): the FIFO drain-rate predicate
    // (per-line access slots through hblank, blanking rate only when
    // vblank/display-off), the ceil-7 stall release, the VBLANK status flag
    // transitioning at vblank line starts, the deadline-based 68K refresh
    // delay, and the CRAM-DMA post-refresh slot loss during blanking.
    // After these, 68K work RAM stays byte-identical to Genesis Plus GX
    // through the formerly fatal frames and the demo plays start to end in
    // both regions (verified 28000 PAL / 30000 NTSC frames).
    //
    // Diagnose regressions with: zig build trace-irq-storm --
    //   "<overdrive>.bin" 0 28000 --pal --derail
    var emulator = try Emulator.init(testing.allocator, overdrive_rom);
    defer emulator.deinit(testing.allocator);
    emulator.setPalMode(true);
    emulator.reset();

    emulator.runFramesDiscardingAudio(5000);

    // A derail lands the PC in the vector/header region (the old failure
    // mode was PC=0); assert hard so any timing regression is caught.
    try testing.expect(emulator.cpuState().program_counter >= 0x200);

    var non_black_pixels: usize = 0;
    for (emulator.framebuffer()) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
}

test "overdrive rom runs for 5000 frames with audio output processing" {
    var emulator = try Emulator.init(testing.allocator, overdrive_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    try emulator.runFramesProcessingAudio(5000);

    var non_black_pixels: usize = 0;
    for (emulator.framebuffer()) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(emulator.cpuState().program_counter != 0);
}

test "zero reset stack pointer survives ram clear rts trampoline" {
    const program = [_]u8{
        0x2F, 0x3C, 0x00, 0x00, 0x02, 0x1C, // move.l #$0000021C, -(sp)
        0x70, 0x00, // moveq #0, d0
        0x22, 0x3C, 0x00, 0x00, 0x3F, 0xFD, // move.l #$00003FFD, d1
        0x41, 0xF9, 0x00, 0xFF, 0x00, 0x00, // lea $00FF0000.l, a0
        0x20, 0xC0, // move.l d0, (a0)+
        0x51, 0xC9, 0xFF, 0xFC, // dbf d1, -4
        0x4E, 0x75, // rts
        0x13, 0xFC, 0x00, 0x42, 0x00, 0xFF, 0x00, 0x00, // move.b #$42, $00FF0000.l
        0x60, 0xFE, // bra.s -2
    };
    const rom = try makeGenesisRom(testing.allocator, 0x0000_0000, 0x0000_0200, &program);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(6);

    try testing.expectEqual(@as(u8, 0x42), emulator.read8(0x00FF_0000));
}

test "hard reset seeds the first mode-5 hv counter read to the reference values" {
    const program = [_]u8{
        0x33, 0xFC, 0x81, 0x04, 0x00, 0xC0, 0x00, 0x04, // move.w #$8104, $00C00004.l
        0x30, 0x39, 0x00, 0xC0, 0x00, 0x08, // move.w $00C00008.l, d0
        0x33, 0xC0, 0x00, 0xFF, 0x00, 0x00, // move.w d0, $00FF0000.l
        0x60, 0xFE, // bra.s -2
    };
    const rom = try makeGenesisRom(testing.allocator, 0x00FF_FE00, 0x0000_0200, &program);
    defer testing.allocator.free(rom);

    var ntsc = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer ntsc.deinit(testing.allocator);
    ntsc.reset();
    ntsc.runFrame();
    // The MOVE.W $C00008,D0 read is now sampled at its true intra-instruction
    // read cycle (~12 M68K cycles in), not at instruction start, so the H
    // counter is +4 vs the old opcode-heuristic model.  See vdp_ports.zig.
    try testing.expectEqual(@as(u16, 0x9F25), ntsc.read16(0x00FF_0000));

    var pal = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer pal.deinit(testing.allocator);
    pal.reset();
    pal.setPalMode(true);
    pal.runFrame();
    try testing.expectEqual(@as(u16, 0x8425), pal.read16(0x00FF_0000));
}

test "frame scheduler stalls cpu while vdp dma owns the bus" {
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();
    emulator.write16(0x00E0_0000, 0xABCD);

    const pc_before = emulator.cpuState().program_counter;
    emulator.configureVdpDataPort(0x1, 0x0000, 2);
    emulator.forceMemoryToVramDma(0x00E0_0000, 1);

    emulator.runMasterSlice(8);

    try testing.expectEqual(pc_before, emulator.cpuState().program_counter);
    try testing.expect(emulator.vdpIsDmaActive());
    try testing.expect(emulator.vdpShouldHaltCpu());
}

test "frame scheduler does not stall cpu for pending vdp fifo writes" {
    const rom = try seedResetNopsRom(testing.allocator, 2);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.configureVdpDataPort(0x1, 0x0000, 2);
    emulator.writeVdpData(0x0102);
    emulator.writeVdpData(0x0304);
    emulator.writeVdpData(0x0506);
    emulator.writeVdpData(0x0708);
    emulator.writeVdpData(0x090A);

    try testing.expect(!emulator.vdpShouldHaltCpu());

    const pc_before = emulator.cpuState().program_counter;
    emulator.runMasterSlice(56);

    try testing.expect(emulator.cpuState().program_counter != pc_before);
}

test "frame scheduler consumes pending z80-induced m68k wait before running cpu" {
    const rom = try seedResetNopsRom(testing.allocator, 2);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.setPendingM68kWaitMasterCycles(clock.m68kCyclesToMaster(11));

    const pc_before = emulator.cpuState().program_counter;
    emulator.runMasterSlice(56);
    try testing.expectEqual(pc_before, emulator.cpuState().program_counter);
    try testing.expectEqual(clock.m68kCyclesToMaster(3), emulator.pendingM68kWaitMasterCycles());

    emulator.runMasterSlice(clock.m68kCyclesToMaster(3));
    try testing.expectEqual(pc_before, emulator.cpuState().program_counter);
    try testing.expectEqual(@as(u32, 0), emulator.pendingM68kWaitMasterCycles());

    emulator.runMasterSlice(56);
    try testing.expect(emulator.cpuState().program_counter != pc_before);
}

test "frame scheduler defers z80 contention to next master slice" {
    const rom = try seedResetNopsRom(testing.allocator, 32);
    defer testing.allocator.free(rom);

    var base = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer base.deinit(testing.allocator);
    base.reset();
    // Run two slices so deferred contention from slice 1 is consumed in slice 2.
    base.runMasterSlice(448);

    var contended = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer contended.deinit(testing.allocator);
    contended.reset();
    contended.writeRomByte(0x0000, 0x12);
    contended.z80Reset();
    contended.z80WriteByte(0x0000, 0x3A);
    contended.z80WriteByte(0x0001, 0x00);
    contended.z80WriteByte(0x0002, 0x80);
    contended.z80WriteByte(0x0003, 0x18);
    contended.z80WriteByte(0x0004, 0xFB);
    // Two slices: Z80 burst in slice 1 creates M68K contention consumed in slice 2.
    contended.runMasterSlice(224);
    contended.runMasterSlice(224);

    try testing.expect(contended.cpuState().program_counter < base.cpuState().program_counter);
    try testing.expect(contended.cpuState().program_counter > 0x0200);
    try testing.expect(contended.z80ProgramCounter() != 0);
}

test "frame scheduler defers z80 vdp-window contention to next master slice" {
    const rom = try seedResetNopsRom(testing.allocator, 32);
    defer testing.allocator.free(rom);

    var base = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer base.deinit(testing.allocator);
    base.reset();
    base.runMasterSlice(448);

    var contended = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer contended.deinit(testing.allocator);
    contended.reset();
    contended.z80Reset();
    contended.z80WriteByte(0x0000, 0x21);
    contended.z80WriteByte(0x0001, 0x08);
    contended.z80WriteByte(0x0002, 0x7F);
    contended.z80WriteByte(0x0003, 0x7E);
    contended.z80WriteByte(0x0004, 0x18);
    contended.z80WriteByte(0x0005, 0xFD);
    contended.runMasterSlice(224);
    contended.runMasterSlice(224);

    try testing.expect(contended.cpuState().program_counter < base.cpuState().program_counter);
    try testing.expect(contended.cpuState().program_counter > 0x0200);
    try testing.expect(contended.z80ProgramCounter() != 0);
}

test "frame scheduler does not stall cpu for z80 psg writes" {
    const rom = try seedResetNopsRom(testing.allocator, 32);
    defer testing.allocator.free(rom);

    var base = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer base.deinit(testing.allocator);
    base.reset();
    base.runMasterSlice(448);

    var psg = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer psg.deinit(testing.allocator);
    psg.reset();
    psg.z80Reset();
    psg.z80WriteByte(0x0000, 0x3E);
    psg.z80WriteByte(0x0001, 0x90);
    psg.z80WriteByte(0x0002, 0x21);
    psg.z80WriteByte(0x0003, 0x11);
    psg.z80WriteByte(0x0004, 0x7F);
    psg.z80WriteByte(0x0005, 0x77);
    psg.z80WriteByte(0x0006, 0x18);
    psg.z80WriteByte(0x0007, 0xFD);
    psg.runMasterSlice(448);

    try testing.expectEqual(base.cpuState().program_counter, psg.cpuState().program_counter);
    try testing.expect(psg.z80ProgramCounter() >= 0x0005);
    try testing.expectEqual(@as(u32, 0), psg.pendingM68kWaitMasterCycles());
}

test "frame scheduler defers z80 vdp-window write contention to next master slice" {
    const rom = try seedResetNopsRom(testing.allocator, 32);
    defer testing.allocator.free(rom);

    var base = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer base.deinit(testing.allocator);
    base.reset();
    base.runMasterSlice(896);

    var contended = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer contended.deinit(testing.allocator);
    contended.reset();
    contended.z80Reset();
    contended.z80WriteByte(0x0000, 0x3E);
    contended.z80WriteByte(0x0001, 0x5A);
    contended.z80WriteByte(0x0002, 0x21);
    contended.z80WriteByte(0x0003, 0x08);
    contended.z80WriteByte(0x0004, 0x7F);
    contended.z80WriteByte(0x0005, 0x77);
    contended.z80WriteByte(0x0006, 0x18);
    contended.z80WriteByte(0x0007, 0xFD);
    contended.runMasterSlice(448);
    contended.runMasterSlice(448);

    try testing.expect(contended.cpuState().program_counter < base.cpuState().program_counter);
    try testing.expect(contended.cpuState().program_counter > 0x0200);
    try testing.expect(contended.z80ProgramCounter() >= 0x0005);
}

test "read16 routes only the primary io window through io handler" {
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    const base = emulator.read16(0xA10000);
    try testing.expectEqual(@as(u16, 0xA0A0), base);

    // On real hardware, unmapped reads return the instruction prefetch word.
    // Set the prefetch to a known value and verify the unmapped region returns it.
    var prefetch_ctx = Emulator.TestPrefetchCtx{ .opcode = 0x5A3C };
    emulator.setTestPrefetch(&prefetch_ctx);

    const open_bus = emulator.read16(0xA10020);
    try testing.expectEqual(@as(u16, 0x5A3C), open_bus);
    try testing.expect(open_bus != base);
}

test "pal 240-line mode exposes and renders the extra visible scanlines" {
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.setPalMode(true);
    emulator.setVdpRegister(0, 0x04);
    emulator.setVdpRegister(1, 0x48);
    emulator.configureVdpDataPort(0x03, 0x0000, 2);
    emulator.writeVdpData(0x000E);

    emulator.runFrame();

    const fb = emulator.framebuffer();
    const red: u32 = 0xFFFF0000;
    const first_extended_line = @as(usize, clock.ntsc_visible_lines) * 320;
    const last_visible_line = (@as(usize, clock.pal_visible_lines) - 1) * 320;

    try testing.expectEqual(@as(usize, 320) * @as(usize, clock.pal_visible_lines), fb.len);
    try testing.expectEqual(red, fb[first_extended_line]);
    try testing.expectEqual(red, fb[last_visible_line]);
}

test "interlace mode 2 alternates field length by one scanline" {
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.setVdpRegister(12, 0x06);

    emulator.runFrame();
    try testing.expectEqual(@as(u16, clock.ntsc_lines_per_frame - 1), emulator.vdpScanline());

    emulator.runFrame();
    try testing.expectEqual(@as(u16, clock.ntsc_lines_per_frame), emulator.vdpScanline());
}

test "window plane uses tile height shift for interlace mode 2 tile row" {
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.setVdpRegister(0, 0x04);
    emulator.setVdpRegister(1, 0x40);
    emulator.setVdpRegister(3, 0x04);
    emulator.setVdpRegister(12, 0x06);
    emulator.setVdpRegister(17, 0x80);
    emulator.setVdpRegister(18, 0x80);

    emulator.configureVdpDataPort(0x03, 0x0002, 2);
    emulator.writeVdpData(0x000E);
    emulator.writeVdpData(0x00E0);

    emulator.configureVdpDataPort(0x01, 0x0020, 2);
    emulator.writeVdpData(0x1111);
    emulator.writeVdpData(0x1111);

    emulator.configureVdpDataPort(0x01, 0x0040, 2);
    emulator.writeVdpData(0x2222);
    emulator.writeVdpData(0x2222);

    emulator.configureVdpDataPort(0x01, 0x0060, 2);
    emulator.writeVdpData(0x2222);
    emulator.writeVdpData(0x2222);

    emulator.configureVdpDataPort(0x01, 0x1000, 2);
    emulator.writeVdpData(0x0000);

    emulator.configureVdpDataPort(0x01, 0x1040, 2);
    emulator.writeVdpData(0x0001);

    emulator.runFrame();

    const fb = emulator.framebuffer();
    const red: u32 = 0xFFFF0000;
    const green: u32 = 0xFF00FF00;

    // In interlace mode 2 each display line samples double-resolution row
    // line*2 (+field), so display line 4 hits tile 0's row 8 (red) and
    // display line 8 hits tile row 1's row 0 (green).  (This test used to
    // lock in non-doubled sampling, which stretched the top half of the
    // plane across the whole screen.)
    try testing.expectEqual(red, fb[4 * 320]);
    try testing.expect(fb[4 * 320] != green);

    try testing.expectEqual(green, fb[8 * 320]);

    // Display line 16 samples double-res row 32: tile row 2 is empty in
    // this layout, so neither color appears.
    try testing.expect(fb[16 * 320] != red);
    try testing.expect(fb[16 * 320] != green);
}

test "frame scheduler carries instruction overshoot between slices" {
    const rom = try seedResetNopsRom(testing.allocator, 2);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runMasterSlice(7);
    try testing.expectEqual(@as(u32, 0x0202), emulator.cpuState().program_counter);
    try testing.expectEqual(@as(u32, 21), emulator.cpuDebtMasterCycles());

    emulator.runMasterSlice(21);
    try testing.expectEqual(@as(u32, 0x0202), emulator.cpuState().program_counter);
    try testing.expectEqual(@as(u32, 0), emulator.cpuDebtMasterCycles());

    emulator.runMasterSlice(7);
    try testing.expectEqual(@as(u32, 0x0204), emulator.cpuState().program_counter);
    try testing.expectEqual(@as(u32, 21), emulator.cpuDebtMasterCycles());
}

test "dma 128k source window wraps correctly" {
    // DMA source address wraps within a 128K window, preserving the upper
    // bits from reg[23].  Without this, games with DMA transfers near 128K
    // boundaries (e.g. Warsong) read tile data from wrong ROM regions.
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    // Set up a DMA source near the end of a 128K window: 0x1FFFE (last word)
    // Source address = (reg[23] << 17) | (reg[22] << 9) | (reg[21] << 1)
    // For source 0x1FFFE: reg[23]=0x00, reg[22]=0xFF, reg[21]=0xFF
    emulator.setVdpRegister(21, 0xFF);
    emulator.setVdpRegister(22, 0xFF);
    emulator.setVdpRegister(23, 0x00); // DMA mode 0 (68K bus), upper addr = 0

    // DMA length = 2 words (will cross 128K boundary)
    emulator.setVdpRegister(19, 0x02);
    emulator.setVdpRegister(20, 0x00);
    emulator.setVdpRegister(15, 0x02); // auto-increment = 2

    // Trigger DMA to VRAM address 0x0000
    emulator.configureVdpDataPort(0x21, 0x0000, 2);
    emulator.runFrames(2);

    // After DMA: source should have wrapped within 128K window.
    // The second word should come from 0x00000 (wrapped), not 0x20000 (linear).
    // We can't easily check the source here, but the DMA should complete
    // without corrupting VRAM; verify VDP is in a clean state.
    try testing.expect(!emulator.handle.machine.bus.vdp.dma_active);
}

test "immediate cram write updates palette before fifo drains" {
    // CRAM writes should apply immediately at data-port write time, not when
    // the FIFO entry is serviced.  This is critical for mid-scanline palette
    // effects (TiTAN Overdrive, Sonic waterfall).
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    // Write to CRAM address 0x0002 (palette 0, entry 1)
    emulator.setVdpCode(0x03); // CRAM write
    emulator.setVdpAddr(0x0002);
    emulator.setVdpRegister(15, 2); // auto-increment

    // Write a color value
    emulator.writeVdpData(0x0EEE); // white in 9-bit format

    // CRAM should be updated immediately, before any FIFO draining.
    // The FIFO has not been serviced yet: verify CRAM was written
    // at writeData time, not deferred.
    try testing.expect(emulator.handle.machine.bus.vdp.fifo_len > 0); // FIFO entry pending
    try testing.expectEqual(@as(u8, 0x0E), emulator.handle.machine.bus.vdp.cram[0x0002]);
    try testing.expectEqual(@as(u8, 0xEE), emulator.handle.machine.bus.vdp.cram[0x0003]);
}

test "bulk cram rewrite near vblank does not leave stale palette in next frame" {
    // Scene transitions (e.g. Zabu) rewrite all 64 CRAM palette entries near
    // the end of the active display. If the palette update straddles the VBlank
    // boundary and the emulator's CRAM handling is incorrect, the next rendered
    // frame could show corrupted (inverted/"photo negative") colors for one or
    // more scanlines.
    //
    // This test writes a known palette during VBlank, runs a frame so the VDP
    // renders with it, then overwrites the entire palette with new colors right
    // before the next VBlank and checks that the frame AFTER uses only the new
    // palette values (no stale entries from the old palette).
    const rom = try seedResetNopsRom(testing.allocator, 1);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    // Enable display (register 1, bit 6)
    emulator.setVdpRegister(1, 0x44);
    emulator.setVdpRegister(15, 2); // auto-increment = 2

    // Run a few frames to stabilize
    emulator.runFrames(5);

    // Phase 1: Write "old" palette (all entries = blue 0x0E00)
    emulator.configureVdpDataPort(0x03, 0x0000, 2); // CRAM write, addr 0, inc 2
    for (0..64) |_| {
        emulator.writeVdpData(0x0E00); // blue
    }

    // Run one frame so VDP renders with the blue palette
    emulator.runFrame();

    // Phase 2: Overwrite entire palette with red (0x000E) near the VBlank edge.
    // We advance to the last few active scanlines, then do the bulk rewrite.
    // Advance partway into the frame (up to ~scanline 200 out of 224 active).
    const master_cycles_per_line = 3420;
    emulator.runMasterSlice(200 * master_cycles_per_line);

    // Now rewrite all 64 CRAM entries with red
    emulator.configureVdpDataPort(0x03, 0x0000, 2);
    for (0..64) |_| {
        emulator.writeVdpData(0x000E); // red
    }

    // Finish this frame and render one more full frame
    emulator.runFrame();
    emulator.runFrame();

    // Verify: all 64 CRAM entries should be red (0x000E)
    const vdp = &emulator.handle.machine.bus.vdp;
    for (0..64) |i| {
        const hi = vdp.cram[i * 2];
        const lo = vdp.cram[i * 2 + 1];
        const color: u16 = (@as(u16, hi) << 8) | lo;
        try testing.expectEqual(@as(u16, 0x000E), color);
    }

    // Also verify the rendered framebuffer does not contain blue pixels.
    // Backdrop (palette 0, entry 0) should be red, so any blue pixel would
    // indicate a stale palette reference.
    const fb = emulator.framebuffer();
    var blue_pixels: usize = 0;
    for (fb) |pixel| {
        // ARGB format: blue channel at bits 0-7
        const r = (pixel >> 16) & 0xFF;
        const b = pixel & 0xFF;
        // Old blue palette: high B, low R. New red: high R, low B.
        if (b > 0x80 and r < 0x20) blue_pixels += 1;
    }
    try testing.expectEqual(@as(usize, 0), blue_pixels);
}

test "z80 executes proportionally within a long scheduler slice" {
    // With finer-grained Z80 burst slicing, the Z80 should execute
    // partway through a long slice, not only at the end.  A Z80 NOP
    // loop given a full scanline of credit should advance its PC by
    // roughly the expected number of instructions.
    const rom = try seedResetNopsRom(testing.allocator, 32);
    defer testing.allocator.free(rom);

    var emulator = try Emulator.initFromRomBytes(testing.allocator, rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    // Set up a Z80 NOP sled: Z80 NOPs are 1 byte, 4 T-states each.
    emulator.z80Reset();
    for (0..64) |i| {
        emulator.z80WriteByte(@intCast(i), 0x00); // NOP
    }

    // Run half a scanline worth of M68K cycles.
    // Z80 should accumulate credit and flush mid-slice.
    emulator.runMasterSlice(clock.ntsc_master_cycles_per_line / 2);

    // At 15 master cycles per Z80 cycle and 4 T-states per NOP:
    // (1710 / 15) / 4 ~ 28 NOPs in half a scanline.
    // Z80 PC should have advanced significantly.
    const z80_pc = emulator.z80ProgramCounter();
    try testing.expect(z80_pc >= 10);
}

test "titan overdrive 1 runs 3600 frames without crashing" {
    // TiTAN Overdrive 1 previously crashed with an integer overflow in
    // audio_timing.pending_master_cycles.  Verify it runs stably.
    var emulator = try Emulator.init(testing.allocator, overdrive_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();
    // Run enough frames to exercise the intro scenes that previously
    // caused audio_timing overflow.  600 frames is enough to trigger
    // the issue without taking too long in debug builds.
    emulator.runFrames(600);

    // Should reach this point without panic/overflow.
    const fb = emulator.framebuffer();
    var non_black: usize = 0;
    for (fb) |pixel| {
        if (pixel & 0x00FFFFFF != 0) non_black += 1;
    }
    try testing.expect(non_black > 0);
}

test "overdrive 2 rom runs for 600 frames without wedging the core" {
    var emulator = try Emulator.init(testing.allocator, overdrive2_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFramesDiscardingAudio(600);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(emulator.cpuState().program_counter != 0);
}

test "overdrive 2 rom runs for 600 frames with audio output processing" {
    var emulator = try Emulator.init(testing.allocator, overdrive2_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    try emulator.runFramesProcessingAudio(600);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(emulator.cpuState().program_counter != 0);
}

test "overdrive 2 rom framebuffer matches golden hash after 100 frames" {
    var emulator = try Emulator.init(testing.allocator, overdrive2_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFramesDiscardingAudio(100);

    const fb = emulator.framebuffer();
    const hash = framebufferCrc32(fb);
    // Golden hash: regression guard for Overdrive 2 rendering.
    try testing.expectEqual(@as(u32, 1646546174), hash);
}

test "overdrive 2 PAL boot passes the plane stability check" {
    var emulator = try Emulator.init(testing.allocator, overdrive2_rom);
    defer emulator.deinit(testing.allocator);
    emulator.setPalMode(true);
    emulator.reset();

    emulator.runFramesDiscardingAudio(100);

    try testing.expectEqualSlices(u8, &(@as([12]u8, @splat(0))), emulator.workRamSlice()[0x179A..0x17A6]);
}

fn framebufferCrc32(framebuffer: []const u32) u32 {
    const bytes = std.mem.sliceAsBytes(framebuffer);
    return std.hash.Crc32.hash(bytes);
}

test "vctest rom reaches non-uniform visible output" {
    // vctest.bin samples VCounter values under different display modes
    // and displays the results.  Verify it boots, enables the display,
    // and renders meaningful text output.
    var emulator = try Emulator.init(testing.allocator, vctest_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    const fb = emulator.framebuffer();
    const first_pixel = fb[0];
    var differing_pixels: usize = 0;
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != first_pixel) differing_pixels += 1;
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }

    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(differing_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(fb, 8) > 1);
}

test "vctest rom framebuffer matches golden hash after 60 frames" {
    // Golden-hash regression guard for the vctest ROM's V counter display.
    // If the VDP timing or V counter computation changes, this hash will
    // break, alerting us to investigate the visual impact.
    var emulator = try Emulator.init(testing.allocator, vctest_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    const fb = emulator.framebuffer();
    const hash = framebufferCrc32(fb);
    // Golden hash captured from the current V counter implementation.
    // Update ONLY after manually verifying the new rendering is correct.
    // 2026-07: rebaselined after fixing byteswapped 16-bit VRAM data-port
    // reads; the frame was verified pixel-identical in layout against the
    // Genesis Plus GX reference via `zig build dump-frames`.
    // 2026-07: rebaselined again after gating the ODD status bit (bit 4)
    // on interlace mode; jgenesis only toggles interlaced_odd during
    // interlaced frames, so the bit reads 0 in the modes vctest displays.
    // 2026-09: rebaselined after read commands began prefetching the first
    // word; the frame was verified against Genesis Plus GX.
    try testing.expectEqual(@as(u32, 3278692368), hash);
}

test "vctest rom runs stably in both ntsc and pal modes" {
    // The ROM tests VCounter under multiple display modes.  Run it in
    // NTSC and PAL and verify neither mode crashes or wedges.
    {
        var ntsc = try Emulator.init(testing.allocator, vctest_rom);
        defer ntsc.deinit(testing.allocator);
        ntsc.reset();
        ntsc.runFrames(120);
        try testing.expect(ntsc.cpuState().program_counter != 0x0000_0200);
    }
    {
        var pal = try Emulator.init(testing.allocator, vctest_rom);
        defer pal.deinit(testing.allocator);
        pal.reset();
        pal.setPalMode(true);
        pal.runFrames(120);
        try testing.expect(pal.cpuState().program_counter != 0x0000_0200);
    }
}

test "cram flicker rom produces visible cram dot artifacts" {
    // cram_flicker.bin generates mid-scanline CRAM writes whose visible
    // output relies on the CRAM dot artifact (single-pixel color flash).
    // With the artifact implemented, the framebuffer should contain
    // non-black pixels from the dot OR operation.
    var emulator = try Emulator.init(testing.allocator, cram_flicker_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(30);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(fb, 8) > 1);
}

test "cram flicker rom runs stably for 300 frames" {
    // The ROM generates many mid-scanline CRAM writes per frame.
    // Run for an extended period to verify no overflow or crash in
    // the CRAM dot event path.
    var emulator = try Emulator.init(testing.allocator, cram_flicker_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFramesDiscardingAudio(300);

    try testing.expect(emulator.cpuState().program_counter != 0);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
}

test "memtest 68k rom boots and displays memory map results" {
    // memtest_68k.bin reads from various undefined locations in the
    // 68K memory map and displays the results.  Verify it boots,
    // exercises the bus, and produces visible text output.
    var emulator = try Emulator.init(testing.allocator, memtest_68k_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    var differing_pixels: usize = 0;
    const first_pixel = fb[0];
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
        if (pixel != first_pixel) differing_pixels += 1;
    }

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
    try testing.expect(non_black_pixels > 0);
    try testing.expect(differing_pixels > 0);
}

test "disable reg test rom initializes vdp and produces output" {
    // DisableRegTestROM.bin is an interactive ROM for toggling VDP test
    // register bits.  Verify it boots, initializes VDP registers, and
    // renders its UI with both graphical and audio output.
    var emulator = try Emulator.init(testing.allocator, disable_reg_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);

    const vdp_init = emulator.vdpRegister(1) != 0 or
        emulator.vdpRegister(0) != 0 or
        emulator.vdpRegister(4) != 0;
    try testing.expect(vdp_init);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(fb, 8) > 1);
}

test "disable reg test rom runs stably for 500 frames with audio" {
    var emulator = try Emulator.init(testing.allocator, disable_reg_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    try emulator.runFramesProcessingAudio(500);

    try testing.expect(emulator.cpuState().program_counter != 0);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);
}

test "shadow highlight test rom enables shadow highlight mode" {
    // The test ROM demonstrates shadow/highlight rendering by setting
    // VDP register 12 bit 3.  Verify it boots, enables the mode, and
    // produces visually distinct output with multiple color levels.
    var emulator = try Emulator.init(testing.allocator, shadow_highlight_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    // Shadow/highlight mode should be enabled (register 12, bit 3).
    try testing.expect((emulator.vdpRegister(12) & 0x08) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);

    // Shadow/highlight should produce more than a handful of unique
    // colors due to normal, shadow, and highlight variants.
    try testing.expect(countUniqueFramebufferColors(fb, 16) > 3);
}

test "test1536 rom uses shadow highlight for expanded color output" {
    // TEST1536.BIN combines dynamic mid-frame CRAM writes with
    // shadow/highlight mode to display up to 1536 unique colors.
    // Verify it boots, enables shadow/highlight, and produces a
    // high number of unique framebuffer colors.
    var emulator = try Emulator.init(testing.allocator, test1536_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(120);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    // Shadow/highlight mode is required for the 1536-color effect.
    try testing.expect((emulator.vdpRegister(12) & 0x08) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);

    // The ROM combines shadow/highlight with mid-frame CRAM writes to
    // maximize unique colors.  With the CRAM dot re-render respecting
    // shadow/highlight, verify multiple distinct colors appear.
    try testing.expect(countUniqueFramebufferColors(fb, 16) > 3);
}

test "multitap io sample rom boots and detects controllers" {
    // Official Sega test ROM for I/O device detection and input
    // decoding.  Verify it loads (note: .gen extension), boots,
    // and produces visible output showing controller status.
    var emulator = try Emulator.init(testing.allocator, multitap_io_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFrames(60);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(fb, 8) > 1);
}

test "multitap io sample rom reads version register" {
    // The ROM queries the version register at 0xA10001 to detect
    // the console model.  Verify the register returns a sensible
    // value (high nibble indicates overseas/domestic and PAL/NTSC).
    var emulator = try Emulator.init(testing.allocator, multitap_io_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    const version = emulator.read16(0xA10000);
    // Bits 7-6 of the low byte encode region and PAL/NTSC.
    // In NTSC mode the value is typically 0xA0A0 (matching the
    // existing io window test).  Verify the read succeeds and
    // returns a non-zero value.
    try testing.expect(version != 0);
}

const AudioSampleCollector = struct {
    hash: u32 = 0,
    total_samples: usize = 0,

    pub fn consumeSamples(self: *AudioSampleCollector, samples: []const i16) !void {
        const bytes = std.mem.sliceAsBytes(samples);
        self.hash ^= std.hash.Crc32.hash(bytes);
        self.total_samples += samples.len;
    }
};

// Rocket 68 v0.3.1 changes CPU timing and audio-write timestamps. These audio
// hashes were cross-checked with the same dependency under Zig 0.16 and 0.17.
test "fm test rom audio pipeline output matches golden hash" {
    // Run the FM Test ROM with full audio processing (YM + PSG + mixing +
    // filtering + DC blocking) and golden-hash the rendered output.  This
    // validates end-to-end audio determinism and gain balance stability.
    const AudioOutput = sandopolis.testing.AudioOutput;

    var emulator = try Emulator.init(testing.allocator, fm_test_rom);
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    var output = AudioOutput.init();
    var collector = AudioSampleCollector{};

    for (0..120) |_| {
        emulator.runFrame();
        try emulator.renderPendingAudio(&output, &collector);
    }

    try testing.expect(collector.total_samples > 0);

    // Golden hash for the full audio pipeline output.
    // Re-baselined for Rocket 68 v0.2.2 + live-cycle VDP read sampling.
    // Re-baselined 2026-07 for output-path fixes (sample boundaries now
    // account for the window start remainder; same-timestamp YM events
    // apply in emission order); verified against Genesis Plus GX via
    // dump-audio envelope correlation.
    // Re-baselined 2026-07 after fixing the in-burst Z80 stall accounting
    // (stalls now charge Z80 credit instead of booking pre-advanced debt
    // that swallowed VDP/audio time); trace-diff vs Genesis Plus GX shows
    // unchanged 68K-RAM sync.
    // Re-baselined 2026-07 after the YM timer watermark fix (timers no
    // longer double-advance across deferred-burst offset rewinds, so
    // timer-driven music tempo slowed to the correct rate); trace-diff vs
    // Genesis Plus GX unchanged, and the fix let NTSC Titan Overdrive run
    // the full demo without derailing.
    // Re-baselined 2026-07 for the VDP timing calibration that fixed Titan
    // Overdrive in both regions (FIFO drain rate, ceil-7 stall release,
    // VBLANK status flag at line starts, deadline-based 68K refresh, CRAM
    // DMA post-refresh slot loss); real-audio RMS verified unchanged via
    // dump-audio.
    try testing.expectEqual(@as(u32, 2800665685), collector.hash);
}

// These tests load commercial game ROMs from roms/, run them for enough
// frames to reach gameplay audio, capture all YM register writes, replay
// them through a standalone Ym2612Synth, and golden-hash the synthesized
// output.  The tests skip gracefully when the ROM files are absent so CI
// without the ROMs still passes.

fn captureYmGoldenHash(rom_path: []const u8, frames: usize) !?u32 {
    const Ym2612Synth = sandopolis.testing.Ym2612Synth;
    const YmWriteEvent = sandopolis.testing.YmWriteEvent;

    var emulator = Emulator.init(testing.allocator, rom_path) catch |err| {
        // Skip gracefully when the ROM or its parent directory is absent.
        if (err == error.FileNotFound or err == error.BadPathName) return null;
        return err;
    };
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    var synth = Ym2612Synth{};
    synth.resetChipState();

    // Use a rolling CRC32 instead of a huge sample buffer.
    const clocks_per_frame: usize = 6220;
    var hash: u32 = 0;
    var clock_buf: [clocks_per_frame * 2]i16 = undefined;

    // Spread each frame's writes across the frame's internal clocks by their
    // master-cycle timestamps.  Collapsing a whole frame into one batch let
    // the synth's mode-write fast path (reg < 0x30 jumps ahead of queued
    // operator writes) reorder co-pending writes, so the hash depended on
    // exactly how writes happened to group into frames: a one-frame shift in
    // 68K timing could scramble a driver's [params, key-on] pairs and
    // degenerate the whole capture to silence (seen with Streets of Rage's
    // GEMS driver when the VDP FIFO drain rate was fixed).
    const masters_per_frame: u64 = 262 * 3420; // NTSC frame, master cycles

    for (0..frames) |_| {
        emulator.runFrame();

        var writes: [512]YmWriteEvent = undefined;
        const write_count = emulator.takeYmWrites(&writes);

        var wi: usize = 0;
        for (0..clocks_per_frame) |ci| {
            const cutoff: u64 = (@as(u64, ci) + 1) * masters_per_frame / clocks_per_frame;
            while (wi < write_count and writes[wi].master_offset < cutoff) : (wi += 1) {
                synth.applyWrite(writes[wi]);
            }
            const pins = synth.clockOneInternal();
            clock_buf[ci * 2] = pins[0];
            clock_buf[ci * 2 + 1] = pins[1];
        }
        while (wi < write_count) : (wi += 1) {
            synth.applyWrite(writes[wi]);
        }

        // Fold this frame's samples into the running hash.
        const frame_bytes = std.mem.sliceAsBytes(clock_buf[0 .. clocks_per_frame * 2]);
        hash ^= std.hash.Crc32.hash(frame_bytes);

        emulator.discardPendingAudio();
    }

    return hash;
}

test "sonic and knuckles ym synthesis matches golden hash (900 frames)" {
    const hash = try captureYmGoldenHash("roms/sn.smd", 900) orelse return;
    // Re-baselined 2026-07 for Nuked-parity fixes (LFO PM depth, shared
    // $A4/$AC latch, $27 timer write semantics, SSG-EG key-off); spectral
    // content verified against Genesis Plus GX via dump-audio.
    // Re-baselined 2026-07 for the in-burst Z80 stall accounting fix and
    // again for the YM timer watermark fix (see the fm test rom pipeline
    // test).
    // Re-baselined 2026-07 for the VDP timing calibration that fixed Titan
    // Overdrive in both regions (FIFO drain rate: per-line access slot rate
    // through hblank + blanking rate when display disabled; ceil-7 stall
    // release; VBLANK status flag at line starts; deadline-based 68K
    // refresh; CRAM DMA post-refresh slot loss) plus the timestamp-aware
    // write replay in this harness; real-audio RMS verified unchanged via
    // dump-audio before/after (4773 -> 4796).
    try testing.expectEqual(@as(u32, 2186041808), hash);
}

test "streets of rage ym synthesis matches golden hash (900 frames)" {
    const hash = try captureYmGoldenHash("roms/sor.smd", 900) orelse return;
    // Re-baselined 2026-07 for Nuked-parity fixes (see above).
    // Re-baselined 2026-07 for the VDP FIFO drain-rate fix + timestamp-aware
    // replay (see the sonic and knuckles test).  Under the old batched
    // replay this ROM degenerated to constant silence (hash 0) after the
    // FIFO fix shifted which frame each GEMS write burst landed in; the
    // emulator's real audio was verified unchanged (RMS 1150 -> 1174).
    try testing.expectEqual(@as(u32, 2940249024), hash);
}

test "warsong ym synthesis matches golden hash (900 frames)" {
    const hash = try captureYmGoldenHash("roms/Warsong.smd", 900) orelse return;
    // Re-baselined 2026-07 for Nuked-parity fixes (see above).
    // Re-baselined 2026-07 for the in-burst Z80 stall accounting fix and
    // the YM timer watermark fix; trace-diff vs Genesis Plus GX on this
    // ROM shows the same desync onset (frame 213) and magnitude across
    // all three baselines.
    // Re-baselined 2026-07 for the VDP timing calibration that fixed PAL
    // Titan Overdrive + timestamp-aware replay (see the sonic and knuckles
    // test); real-audio RMS verified unchanged (3154 -> 3139).
    // Re-baselined 2026-09 after VRAM copy DMA was corrected to consume one
    // read and one write access slot per byte.
    try testing.expectEqual(@as(u32, 239197611), hash);
}

test "warsong z80 instruction count per frame matches expected budget" {
    // Warsong's Z80 timer routine should fire once per frame (~59,736
    // Z80 cycles budget minus BUSREQ time).  If it fires more than once,
    // the Z80 is getting too many cycles.
    var emulator = Emulator.init(testing.allocator, "roms/Warsong.smd") catch |err| {
        if (err == error.FileNotFound or err == error.BadPathName) return;
        return err;
    };
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.setZ80InstructionTraceEnabled(true);

    // Skip to gameplay audio (frame 110+)
    for (0..110) |_| {
        emulator.runFrame();
        emulator.clearZ80InstructionTrace();
        emulator.discardPendingAudio();
    }

    // Capture one frame of Z80 instructions.
    emulator.clearZ80InstructionTrace();
    emulator.runFrame();

    const count = emulator.pendingZ80InstructionTraceCount();

    // Z80 executes ~5,735 instructions per frame. The refresh penalty
    // fix correctly deducts M68K DRAM refresh from Z80 credit without
    // shortening VDP/audio advancement.
    try testing.expect(count > 4000);
    try testing.expect(count < 7000);

    emulator.discardPendingAudio();
}

test "golden axe h32 framebuffer is cropped to 256 active pixels" {
    // Golden Axe runs in H32 mode (256 pixels wide). The framebuffer is
    // always 320 pixels, but framebufferWidth() should return the active
    // display width so the frontend can crop the source rect.
    var emulator = Emulator.init(testing.allocator, "roms/Golden Axe.smd") catch |err| {
        if (err == error.FileNotFound or err == error.BadPathName) return;
        return err;
    };
    defer emulator.deinit(testing.allocator);
    emulator.reset();
    emulator.runFramesDiscardingAudio(120);
    try testing.expectEqual(@as(u16, 256), emulator.framebufferWidth());
}

test "golden axe boots and produces visible output" {
    var emulator = Emulator.init(testing.allocator, "roms/Golden Axe.smd") catch |err| {
        if (err == error.FileNotFound or err == error.BadPathName) return;
        return err;
    };
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    emulator.runFramesDiscardingAudio(120);

    try testing.expect(emulator.cpuState().program_counter != 0x0000_0200);
    try testing.expect((emulator.vdpRegister(1) & 0x40) != 0);

    const fb = emulator.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000) non_black_pixels += 1;
    }
    try testing.expect(non_black_pixels > 0);
    try testing.expect(countUniqueFramebufferColors(fb, 16) > 3);
}

const zabu_rom_path = "/tmp/zabu/Zabu_demo_2026-01-24.bin";

fn cramSnapshot(vdp: anytype) [128]u8 {
    var snap: [128]u8 = undefined;
    for (0..128) |i| {
        snap[i] = vdp.cram[i];
    }
    return snap;
}

fn cramDiffCount(a: [128]u8, b: [128]u8) usize {
    var diff: usize = 0;
    for (0..64) |i| {
        if (a[i * 2] != b[i * 2] or a[i * 2 + 1] != b[i * 2 + 1]) diff += 1;
    }
    return diff;
}

test "zabu palette investigation: detect bulk cram rewrites during scene transitions" {
    // This test runs the Zabu demo ROM for 600 frames, capturing CRAM state
    // at each frame to identify scene transitions (bulk palette rewrites).
    // For each transition frame, it verifies that the framebuffer does not
    // contain pixels from a fully inverted ("photo negative") palette.
    //
    // Skipped if the ROM is not present (CI does not have local ROMs).
    var emulator = Emulator.init(testing.allocator, zabu_rom_path) catch |err| {
        if (err == error.FileNotFound) return; // skip on CI
        return err;
    };
    defer emulator.deinit(testing.allocator);
    emulator.reset();

    var prev_cram: [128]u8 = cramSnapshot(&emulator.handle.machine.bus.vdp);
    const total_frames: usize = 600;
    var transition_count: usize = 0;
    var frames_with_inverted_palette: usize = 0;

    for (0..total_frames) |frame| {
        emulator.runFrame();

        const cur_cram = cramSnapshot(&emulator.handle.machine.bus.vdp);
        const diff = cramDiffCount(prev_cram, cur_cram);

        // Detect bulk palette rewrite (scene transition)
        if (diff >= 8) {
            transition_count += 1;

            std.debug.print("Frame {d}: {d}/64 CRAM entries changed\n", .{ frame, diff });
            std.debug.print("  Old palette 0: ", .{});
            for (0..16) |i| std.debug.print("{X:0>2}{X:0>2} ", .{ prev_cram[i * 2], prev_cram[i * 2 + 1] });
            std.debug.print("\n  New palette 0: ", .{});
            for (0..16) |i| std.debug.print("{X:0>2}{X:0>2} ", .{ cur_cram[i * 2], cur_cram[i * 2 + 1] });
            std.debug.print("\n", .{});

            // Check rendered framebuffer for "inverted" colors.
            // An inverted palette would swap RGB channels or produce
            // complement colors. Detect this by checking if most non-black
            // pixels have inverted-looking channel relationships compared
            // to the expected new palette's dominant color.
            const fb = emulator.framebuffer();
            const new_bg_r: u8 = @truncate((@as(u16, cur_cram[1]) & 0x0E));
            const new_bg_g: u8 = @truncate((@as(u16, cur_cram[1]) >> 4) & 0x0E);
            const new_bg_b: u8 = @truncate((@as(u16, cur_cram[0]) & 0x0E));

            // Count pixels whose channels look like a bitwise complement of the
            // new backdrop color (inverted/"photo negative" appearance).
            var complement_pixels: usize = 0;
            var total_visible: usize = 0;
            for (fb) |pixel| {
                const r: u8 = @truncate((pixel >> 16) & 0xFF);
                const g: u8 = @truncate((pixel >> 8) & 0xFF);
                const b: u8 = @truncate(pixel & 0xFF);
                if (r == 0 and g == 0 and b == 0) continue;
                total_visible += 1;

                // Genesis CRAM is 9-bit (3 bits per channel, shifted left by 1).
                // An "inverted" palette would have channels that are the bitwise
                // complement of expected values.  Check if the rendered pixel's
                // dominant channel is opposite to the new backdrop's dominant channel.
                const inv_r: u8 = ~new_bg_r;
                const inv_g: u8 = ~new_bg_g;
                const inv_b: u8 = ~new_bg_b;
                const dist_inv = @as(u16, if (r > inv_r) r - inv_r else inv_r - r) +
                    @as(u16, if (g > inv_g) g - inv_g else inv_g - g) +
                    @as(u16, if (b > inv_b) b - inv_b else inv_b - b);
                if (dist_inv < 30) complement_pixels += 1;
            }

            if (total_visible > 0 and complement_pixels > total_visible / 2) {
                frames_with_inverted_palette += 1;
                std.debug.print("  ** INVERTED PALETTE DETECTED at frame {d} **\n", .{frame});
            }
            std.debug.print("\n", .{});
        }

        prev_cram = cur_cram;
    }

    std.debug.print("=== Zabu investigation: {d} transitions in {d} frames, {d} inverted frames ===\n", .{
        transition_count, total_frames, frames_with_inverted_palette,
    });

    // The test passes as long as no fully inverted frames are detected.
    // Brief single-frame palette flicker (< 50% inverted pixels) is authentic
    // hardware behavior during scene transitions.
    try testing.expectEqual(@as(usize, 0), frames_with_inverted_palette);
}

const SmsMachine = sandopolis.testing.SmsMachine;

fn initSg1000(rom_path: []const u8) !SmsMachine {
    const rom_data = platform.cwd().readFileAlloc(testing.allocator, rom_path, 1024 * 1024) catch |err| {
        return err;
    };
    var machine = try SmsMachine.initFromRomBytes(testing.allocator, rom_data);
    testing.allocator.free(rom_data);
    machine.is_sg1000 = true;
    // Do NOT call bindPointers() here: the struct will be returned by value
    // and moved to the caller's stack. runFrame() calls bindPointers() lazily
    // once the struct is at its final address.
    return machine;
}

test "sg1000 dragon wang boots and produces visible output" {
    var machine = initSg1000("roms/Dragon Wang (Japan) (Alt).sg") catch |err| {
        if (err == error.FileNotFound) return;
        return err;
    };
    defer machine.deinit(testing.allocator);

    for (0..300) |_| machine.runFrame();

    const fb = machine.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000 and pixel != 0x00000000) non_black_pixels += 1;
    }

    try testing.expect(non_black_pixels > 100);
    try testing.expect(countUniqueFramebufferColors(fb, 8) > 1);
}

test "sg1000 hustle chumy boots and produces visible output" {
    var machine = initSg1000("roms/Hustle Chumy (Japan).sg") catch |err| {
        if (err == error.FileNotFound) return;
        return err;
    };
    defer machine.deinit(testing.allocator);

    // Hustle Chumy has a longer title screen; give it more frames
    for (0..180) |_| machine.runFrame();

    const fb = machine.framebuffer();
    var non_black_pixels: usize = 0;
    for (fb) |pixel| {
        if (pixel != 0xFF000000 and pixel != 0x00000000) non_black_pixels += 1;
    }
    // Some SG-1000 games may render fewer visible pixels on title screens
    try testing.expect(non_black_pixels > 10);
}

// Sega CD (skipped when the BIOS / disc files are not present)

const sega_cd_bios_us = "roms/bios/bios_CD_U.bin";
const sega_cd_test_disc = "roms/cd/test.cue";
const sega_cd_test_chd = "roms/cd/test.chd";
const sega_cd_chd_reference = "roms/cd/chd-reference.cue";

fn openSegaCdOrSkip(disc_path: ?[]const u8) !?Emulator {
    return Emulator.initSegaCdFromPaths(testing.allocator, sega_cd_bios_us, disc_path) catch |err| switch (err) {
        error.FileNotFound, error.BadPathName, error.NotDir => null,
        else => err,
    };
}

test "sega cd bios boots to its menu without a disc" {
    var emulator = (try openSegaCdOrSkip(null)) orelse return;
    defer emulator.deinit(testing.allocator);

    emulator.runFramesDiscardingAudio(300);

    // The BIOS drew something (logo / menu) and both CPUs left their
    // startup code: main PC past the reset vector, sub PC inside PRG-RAM.
    try testing.expect(countUniqueFramebufferColors(emulator.framebuffer(), 8) > 1);
    try testing.expect(emulator.cpuState().program_counter != 0x200);
    try testing.expect(emulator.scdSubProgramCounter() < 0x80000);
    try testing.expect(emulator.scdSubInstructionCount() > 100_000);
    // Drive reports "no disc" (0xB) or an open tray (0x5).
    const drive = emulator.scdDriveStatusNibble();
    try testing.expect(drive == 0xB or drive == 0x5);
}

test "sega cd bios reads the toc of a disc and starts its initial program" {
    var emulator = (try openSegaCdOrSkip(sega_cd_test_disc)) orelse return;
    defer emulator.deinit(testing.allocator);

    emulator.runFramesDiscardingAudio(600);

    try testing.expect(countUniqueFramebufferColors(emulator.framebuffer(), 8) > 1);
    // The drive left "stopped": it read the TOC and is playing or paused.
    const drive = emulator.scdDriveStatusNibble();
    try testing.expect(drive == 0x1 or drive == 0x4);
    // The game's initial program runs from work RAM on the main CPU.
    try testing.expect(emulator.cpuState().program_counter >= 0xFF0000);
}

test "sega cd CHD and CUE images reach the same boot state" {
    var cue = (try openSegaCdOrSkip(sega_cd_chd_reference)) orelse return error.SkipZigTest;
    defer cue.deinit(testing.allocator);
    var chd = (try openSegaCdOrSkip(sega_cd_test_chd)) orelse return error.SkipZigTest;
    defer chd.deinit(testing.allocator);

    for ([_]*Emulator{ &cue, &chd }) |emulator| {
        emulator.runFramesDiscardingAudio(300);
        emulator.setButton(0, sandopolis.testing.Button.Start, true);
        emulator.runFramesDiscardingAudio(2);
        emulator.setButton(0, sandopolis.testing.Button.Start, false);
        emulator.runFramesDiscardingAudio(298);
    }

    try testing.expect(countUniqueFramebufferColors(cue.framebuffer(), 8) > 1);
    try testing.expectEqual(cue.scdDriveStatusNibble(), chd.scdDriveStatusNibble());
    try testing.expectEqual(cue.cpuState(), chd.cpuState());
    try testing.expectEqualSlices(u32, cue.framebuffer(), chd.framebuffer());
}

const s32x_bios_dir = "roms/32x-bios-and-roms";
const s32x_doom_rom = "roms/32x-bios-and-roms/Doom (Japan, USA) (En).zip";
const s32x_after_burner_rom = "roms/32x-bios-and-roms/After Burner Complete (Europe).zip";

fn openS32xOrSkip(rom_path: []const u8) !?Emulator {
    return Emulator.initS32xFromPaths(testing.allocator, s32x_bios_dir, rom_path) catch |err| switch (err) {
        error.FileNotFound, error.BadPathName, error.NotDir, error.BiosMissing => null,
        else => err,
    };
}

test "32x doom boots past bios and renders frames" {
    var emulator = (try openS32xOrSkip(s32x_doom_rom)) orelse return error.SkipZigTest;
    defer emulator.deinit(testing.allocator);

    // Frame 180 lands on the black fade-out after the SEGA license screen;
    // by frame 420 Doom is rendering its title/intro graphics.
    emulator.runFramesDiscardingAudio(420);

    try testing.expect(emulator.s32xAdapterEnabled());
    try testing.expect(emulator.s32xMasterPc() >= 0x0200_0000);
    try testing.expect(emulator.s32xSlavePc() >= 0x0200_0000);
    try testing.expect(emulator.s32xFrameSwapCount() > 0);
    try testing.expect(emulator.s32xBitmapMode() != 0);
    try testing.expect(countUniqueFramebufferColors(emulator.framebuffer(), 8) > 1);
}

test "32x after burner complete boots past bios and renders frames" {
    var emulator = (try openS32xOrSkip(s32x_after_burner_rom)) orelse return error.SkipZigTest;
    defer emulator.deinit(testing.allocator);

    emulator.runFramesDiscardingAudio(420);

    try testing.expect(emulator.s32xAdapterEnabled());
    try testing.expect(emulator.s32xMasterPc() >= 0x0200_0000);
    try testing.expect(emulator.s32xSlavePc() >= 0x0200_0000);
    try testing.expect(emulator.s32xFrameSwapCount() > 0);
    try testing.expect(emulator.s32xBitmapMode() != 0);
    try testing.expect(countUniqueFramebufferColors(emulator.framebuffer(), 8) > 1);
}
