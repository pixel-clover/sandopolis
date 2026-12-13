//! Sega 32X BIOS image handling: validation and directory loading.

const std = @import("std");
const platform = @import("../platform.zig");

pub const g_bios_size: usize = 256;
pub const m_bios_size: usize = 2048;
pub const s_bios_size: usize = 1024;

pub const ValidationError = error{
    BiosWrongSize,
};

pub const BiosSet = struct {
    g_bios: []const u8,
    m_bios: []const u8,
    s_bios: []const u8,

    pub fn validate(self: *const BiosSet) ValidationError!void {
        if (self.g_bios.len != g_bios_size) return error.BiosWrongSize;
        if (self.m_bios.len != m_bios_size) return error.BiosWrongSize;
        if (self.s_bios.len != s_bios_size) return error.BiosWrongSize;
    }
};

pub const OwnedBiosSet = struct {
    g_bios: []u8,
    m_bios: []u8,
    s_bios: []u8,

    pub fn deinit(self: *OwnedBiosSet, allocator: std.mem.Allocator) void {
        allocator.free(self.g_bios);
        allocator.free(self.m_bios);
        allocator.free(self.s_bios);
    }

    pub fn asSet(self: *const OwnedBiosSet) BiosSet {
        return .{
            .g_bios = self.g_bios,
            .m_bios = self.m_bios,
            .s_bios = self.s_bios,
        };
    }
};

fn readFirstExisting(allocator: std.mem.Allocator, dir_path: []const u8, names: []const []const u8, expected_len: usize) ![]u8 {
    for (names) |name| {
        const full_path = try std.fs.path.join(allocator, &.{ dir_path, name });
        defer allocator.free(full_path);

        if (platform.cwd().readFileAlloc(allocator, full_path, expected_len * 2)) |bytes| {
            if (bytes.len != expected_len) {
                allocator.free(bytes);
                return error.BiosWrongSize;
            }
            return bytes;
        } else |_| {}
    }
    return error.BiosMissing;
}

pub fn loadFromDirectory(allocator: std.mem.Allocator, dir_path: []const u8) !OwnedBiosSet {
    const g_names = [_][]const u8{ "32X_G_BIOS.BIN", "32x_g_bios.bin", "bios_32x_g.bin" };
    const m_names = [_][]const u8{ "32X_M_BIOS.BIN", "32x_m_bios.bin", "bios_32x_m.bin" };
    const s_names = [_][]const u8{ "32X_S_BIOS.BIN", "32x_s_bios.bin", "bios_32x_s.bin" };

    const g_bios = try readFirstExisting(allocator, dir_path, &g_names, g_bios_size);
    errdefer allocator.free(g_bios);
    const m_bios = try readFirstExisting(allocator, dir_path, &m_names, m_bios_size);
    errdefer allocator.free(m_bios);
    const s_bios = try readFirstExisting(allocator, dir_path, &s_names, s_bios_size);

    return .{
        .g_bios = g_bios,
        .m_bios = m_bios,
        .s_bios = s_bios,
    };
}

test "32x bios validation accepts valid sizes and rejects wrong sizes" {
    const t = std.testing;
    const g: [g_bios_size]u8 = @splat(0);
    const m: [m_bios_size]u8 = @splat(0);
    const s: [s_bios_size]u8 = @splat(0);

    const good = BiosSet{ .g_bios = &g, .m_bios = &m, .s_bios = &s };
    try good.validate();

    const short_m: [512]u8 = @splat(0);
    const bad = BiosSet{ .g_bios = &g, .m_bios = &short_m, .s_bios = &s };
    try t.expectError(error.BiosWrongSize, bad.validate());
}
