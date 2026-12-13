const std = @import("std");
const testing = std.testing;
const sms_cartridge = @import("sms/cartridge.zig");

pub const SystemType = enum {
    genesis,
    sms,
    gg,
    sg1000,
    /// Mega-CD / Sega CD disc image (CUE/BIN or ISO) run through the CD BIOS.
    segacd,
    /// Sega 32X cartridge ROM.
    s32x,
};

/// Signature at the start of a Sega CD data track's first sector
/// (offset 0 in a 2048-byte user-data image, offset 16 in a 2352-byte raw
/// sector after the 12-byte sync and 4-byte header).
pub const sega_cd_disc_signature = "SEGADISCSYSTEM";

pub fn isSegaCdDiscImage(bytes: []const u8) bool {
    const sig = sega_cd_disc_signature;
    if (bytes.len >= sig.len and std.mem.eql(u8, bytes[0..sig.len], sig)) return true;
    if (bytes.len >= 16 + sig.len and std.mem.eql(u8, bytes[16 .. 16 + sig.len], sig)) return true;
    return false;
}

/// Detect system type from ROM or disc image headers.
pub fn detectSystem(rom: []const u8) SystemType {
    if (sms_cartridge.isSmsRom(rom)) {
        // Check region code to distinguish Game Gear from SMS.
        const meta = sms_cartridge.parseMetadata(rom);
        return switch (meta.region) {
            .game_gear_japanese, .game_gear_export, .game_gear_international => .gg,
            else => .sms,
        };
    }
    if (isSegaCdDiscImage(rom)) return .segacd;
    // 32X ROMs have "SEGA 32X" at offset 0x100 or "MARS" at offset 0x3C0.
    if (rom.len >= 0x108 and std.mem.eql(u8, rom[0x100..0x108], "SEGA 32X")) return .s32x;
    if (rom.len >= 0x3C4 and std.mem.eql(u8, rom[0x3C0..0x3C4], "MARS")) return .s32x;
    // Genesis ROMs have "SEGA" at offset 0x100
    if (rom.len >= 0x104 and std.mem.eql(u8, rom[0x100..0x104], "SEGA")) return .genesis;
    return .genesis;
}

/// Detect system type from file extension alone. Returns null if the
/// extension does not uniquely identify a system (e.g. ".bin" could be
/// Genesis or SMS).
pub fn detectSystemFromExtension(path: []const u8) ?SystemType {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".sg")) return .sg1000;
    if (std.ascii.eqlIgnoreCase(ext, ".gg")) return .gg;
    if (std.ascii.eqlIgnoreCase(ext, ".sms")) return .sms;
    if (std.ascii.eqlIgnoreCase(ext, ".cue")) return .segacd;
    if (std.ascii.eqlIgnoreCase(ext, ".iso")) return .segacd;
    if (std.ascii.eqlIgnoreCase(ext, ".chd")) return .segacd;
    if (std.ascii.eqlIgnoreCase(ext, ".32x")) return .s32x;
    return null;
}

test "detect system from extension" {
    try testing.expectEqual(SystemType.sg1000, detectSystemFromExtension("game.sg").?);
    try testing.expectEqual(SystemType.sg1000, detectSystemFromExtension("path/to/game.SG").?);
    try testing.expectEqual(SystemType.gg, detectSystemFromExtension("game.gg").?);
    try testing.expectEqual(SystemType.sms, detectSystemFromExtension("game.sms").?);
    try testing.expect(detectSystemFromExtension("game.bin") == null);
    try testing.expect(detectSystemFromExtension("game.md") == null);
}

test "detect system from extension after zip stripping" {
    // Regression: .sg.zip files must be detected after the .zip is stripped.
    // The caller (system_machine.zig) strips .zip before calling this function.
    // Verify that the stripped path is detected correctly.
    const path = "roms/Dokidoki Penguin Land (Japan).sg.zip";
    // After stripping .zip:
    const effective = path[0 .. path.len - 4]; // "roms/Dokidoki Penguin Land (Japan).sg"
    try testing.expectEqual(SystemType.sg1000, detectSystemFromExtension(effective).?);
    // The raw .zip path should NOT match (caller must strip first)
    try testing.expect(detectSystemFromExtension(path) == null);
}

test "detect system genesis" {
    var rom: [0x200]u8 = @splat(0);
    @memcpy(rom[0x100..0x104], "SEGA");
    try testing.expectEqual(SystemType.genesis, detectSystem(&rom));
}

test "detect system sms" {
    var rom: [0x8000]u8 = @splat(0);
    @memcpy(rom[0x7FF0..][0..8], "TMR SEGA");
    try testing.expectEqual(SystemType.sms, detectSystem(&rom));
}

test "detect system game gear" {
    var rom: [0x8000]u8 = @splat(0);
    @memcpy(rom[0x7FF0..][0..8], "TMR SEGA");
    rom[0x7FFF] = 0x6C; // Region=game_gear_export(6), size=C
    try testing.expectEqual(SystemType.gg, detectSystem(&rom));
}

test "detect system unknown defaults to genesis" {
    const rom: [0x100]u8 = @splat(0);
    try testing.expectEqual(SystemType.genesis, detectSystem(&rom));
}

test "detect sega cd from disc image extension" {
    try testing.expectEqual(SystemType.segacd, detectSystemFromExtension("game.cue").?);
    try testing.expectEqual(SystemType.segacd, detectSystemFromExtension("Sonic CD (USA).CUE").?);
    try testing.expectEqual(SystemType.segacd, detectSystemFromExtension("game.iso").?);
    try testing.expectEqual(@as(?SystemType, .segacd), detectSystemFromExtension("game.CHD"));
}

test "detect sega cd from disc header in raw sector bytes" {
    // 2048-byte user-data image: header at offset 0.
    var iso: [0x200]u8 = @splat(0);
    @memcpy(iso[0..15], "SEGADISCSYSTEM ");
    try testing.expectEqual(SystemType.segacd, detectSystem(&iso));

    // 2352-byte raw sector: 12-byte sync + 4-byte header precede user data.
    var raw: [0x200]u8 = @splat(0);
    @memcpy(raw[16..31], "SEGADISCSYSTEM ");
    try testing.expectEqual(SystemType.segacd, detectSystem(&raw));
}

test "genesis rom with SEGA header is not misdetected as sega cd" {
    var rom: [0x200]u8 = @splat(0);
    @memcpy(rom[0x100..0x104], "SEGA");
    try testing.expectEqual(SystemType.genesis, detectSystem(&rom));
}
