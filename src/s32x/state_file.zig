//! Sega 32X save-state container ("SND32XST").
//!
//! Layout: Header, embedded Genesis state ("SNDSTATE"), and the 32X board
//! state (BIOSes, M68K vectors, SDRAM, Master/Slave SH-2, system registers,
//! 32X VDP, PWM, and SH-2 sync).

const std = @import("std");
const genesis_state_file = @import("../state_file.zig");
const Machine = @import("../machine.zig").Machine;
const s32x_bios = @import("bios.zig");
const s32x_board = @import("board.zig");
const S32xBoard = s32x_board.S32xBoard;

pub const magic = [8]u8{ 'S', 'N', 'D', '3', '2', 'X', 'S', 'T' };
pub const version: u16 = S32xBoard.state_version;

const Header = struct {
    magic: [8]u8,
    version: u16,
    genesis_len: u32,
};

pub fn saveToBuffer(allocator: std.mem.Allocator, machine: *const Machine) ![]u8 {
    const board = machine.s32x orelse return error.NotS32x;
    const genesis_blob = try genesis_state_file.saveToBuffer(allocator, machine);
    defer allocator.free(genesis_blob);

    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    const w = &aw.writer;
    try genesis_state_file.writeValue(w, Header{
        .magic = magic,
        .version = version,
        .genesis_len = @intCast(genesis_blob.len),
    });
    try w.writeAll(genesis_blob);
    try board.writeState(w, genesis_state_file.writeValue);
    return aw.toOwnedSlice();
}

pub fn loadFromBuffer(allocator: std.mem.Allocator, bytes: []const u8) !Machine {
    var machine: Machine = undefined;
    try loadInto(&machine, allocator, bytes);
    return machine;
}

pub fn loadInto(machine: *Machine, allocator: std.mem.Allocator, bytes: []const u8) !void {
    var reader = genesis_state_file.SliceReader{ .buffer = bytes };
    const header = try genesis_state_file.readValue(&reader, Header);
    if (!std.mem.eql(u8, &header.magic, &magic)) return error.InvalidSaveState;
    if (header.version != version) return error.UnsupportedSaveStateVersion;
    if (header.genesis_len == 0 or header.genesis_len > 80 * 1024 * 1024) return error.InvalidSaveState;

    const genesis_start = reader.pos;
    const genesis_end = genesis_start + header.genesis_len;
    if (genesis_end > bytes.len) return error.InvalidSaveState;
    try genesis_state_file.loadInto(machine, allocator, bytes[genesis_start..genesis_end]);
    errdefer machine.deinit(allocator);
    reader.pos = genesis_end;

    const dummy_g: [s32x_bios.g_bios_size]u8 = @splat(0);
    const dummy_m: [s32x_bios.m_bios_size]u8 = @splat(0);
    const dummy_s: [s32x_bios.s_bios_size]u8 = @splat(0);
    const board = try S32xBoard.create(
        allocator,
        .{ .g_bios = &dummy_g, .m_bios = &dummy_m, .s_bios = &dummy_s },
        machine.bus.cartridge.rom,
        machine.bus.vdp.pal_mode,
    );
    machine.s32x = board; // owned by machine.deinit on error from here on
    try board.readState(&reader, genesis_state_file.readInto);
    if (reader.pos != bytes.len) return error.InvalidSaveState;
    machine.rebindRuntimePointers();
}

const testing = std.testing;

test "32x save state round-trip preserves sh2, sdram, vdp, and pwm state" {
    const g: [s32x_bios.g_bios_size]u8 = @splat(0x11);
    const m: [s32x_bios.m_bios_size]u8 = @splat(0x22);
    const s: [s32x_bios.s_bios_size]u8 = @splat(0x33);
    var rom: [0x1000]u8 = @splat(0);
    @memcpy(rom[0x100..0x108], "SEGA 32X");

    var machine = try Machine.initS32x(testing.allocator, &rom, .{ .g_bios = &g, .m_bios = &m, .s_bios = &s });
    defer machine.deinit(testing.allocator);

    const board = machine.s32x.?;
    board.master.pc = 0x0600_1234;
    board.slave.r[3] = 0xDEAD_BEEF;
    board.sdram[0x42] = 0x99;
    board.vdp.writeRegister(0x00, 0x81);
    board.vdp.writeCram16(4, 0x7C1F);
    board.pwm.cycle_register = 1047;

    const buf = try saveToBuffer(testing.allocator, &machine);
    defer testing.allocator.free(buf);

    var restored = try loadFromBuffer(testing.allocator, buf);
    defer restored.deinit(testing.allocator);

    const rboard = restored.s32x.?;
    try testing.expectEqual(@as(u32, 0x0600_1234), rboard.master.pc);
    try testing.expectEqual(@as(u32, 0xDEAD_BEEF), rboard.slave.r[3]);
    try testing.expectEqual(@as(u8, 0x99), rboard.sdram[0x42]);
    try testing.expect(rboard.vdp.priority);
    try testing.expectEqual(@as(u2, 1), rboard.vdp.bitmap_mode);
    try testing.expectEqual(@as(u16, 0x7C1F), rboard.vdp.readCram16(4));
    try testing.expectEqual(@as(u16, 1047), rboard.pwm.cycle_register);
}

test "32x save state rejects bad magic, wrong version, and truncated buffers" {
    const g: [s32x_bios.g_bios_size]u8 = @splat(0);
    const m: [s32x_bios.m_bios_size]u8 = @splat(0);
    const s: [s32x_bios.s_bios_size]u8 = @splat(0);
    var rom: [0x1000]u8 = @splat(0);
    @memcpy(rom[0x100..0x108], "SEGA 32X");

    var machine = try Machine.initS32x(testing.allocator, &rom, .{ .g_bios = &g, .m_bios = &m, .s_bios = &s });
    defer machine.deinit(testing.allocator);

    const buf = try saveToBuffer(testing.allocator, &machine);
    defer testing.allocator.free(buf);

    var bad_magic = try testing.allocator.dupe(u8, buf);
    defer testing.allocator.free(bad_magic);
    bad_magic[0] = 'X';
    try testing.expectError(error.InvalidSaveState, loadFromBuffer(testing.allocator, bad_magic));

    var bad_ver = try testing.allocator.dupe(u8, buf);
    defer testing.allocator.free(bad_ver);
    bad_ver[8] ^= 1;
    try testing.expectError(error.UnsupportedSaveStateVersion, loadFromBuffer(testing.allocator, bad_ver));

    try testing.expectError(error.EndOfStream, loadFromBuffer(testing.allocator, buf[0 .. buf.len - 10]));
}
