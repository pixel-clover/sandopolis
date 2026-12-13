//! SH7604 4 KB 4-way set-associative CPU cache (and 2-way + 2 KB scratchpad mode).

const std = @import("std");

pub const CacheControlRegister = struct {
    /// Way specification (bits 7..6) for direct address array access.
    way: u2 = 0,
    /// Two-way mode (bit 3): ways 0-1 become 2 KB RAM, ways 2-3 remain cache.
    two_way_mode: bool = false,
    /// Disable data cache replacement (bit 2, OD).
    disable_data_replacement: bool = false,
    /// Disable instruction cache replacement (bit 1, ID).
    disable_instruction_replacement: bool = false,
    /// Cache enable (bit 0, CE).
    cache_enabled: bool = false,

    pub fn read(self: CacheControlRegister) u8 {
        return (@as(u8, self.way) << 6) |
            (@as(u8, @intFromBool(self.two_way_mode)) << 3) |
            (@as(u8, @intFromBool(self.disable_data_replacement)) << 2) |
            (@as(u8, @intFromBool(self.disable_instruction_replacement)) << 1) |
            @intFromBool(self.cache_enabled);
    }

    /// Write CCR. Returns `true` when the cache purge bit (bit 4) is set.
    pub fn write(self: *CacheControlRegister, value: u8) bool {
        self.way = @truncate(value >> 6);
        self.two_way_mode = (value & 0x08) != 0;
        self.disable_data_replacement = (value & 0x04) != 0;
        self.disable_instruction_replacement = (value & 0x02) != 0;
        self.cache_enabled = (value & 0x01) != 0;
        return (value & 0x10) != 0;
    }
};

pub const CpuCache = struct {
    /// 4 KB cache data array (4 ways x 64 lines x 16 bytes), big-endian byte order.
    ram: [4096]u8 = @splat(0),
    /// 19-bit tag per way and entry (address bits 28..10).
    tags: [4][64]u32 = @splat(@splat(0)),
    /// Valid bitmask per way (bit `entry` set when line is valid).
    valid: [4]u64 = @splat(0),
    /// 6-bit pseudo-LRU state per entry.
    lru: [64]u8 = @splat(0),
    ccr: CacheControlRegister = .{},

    pub fn reset(self: *CpuCache) void {
        self.ram = @splat(0);
        self.tags = @splat(@splat(0));
        self.valid = @splat(0);
        self.lru = @splat(0);
        self.ccr = .{};
    }

    pub fn purge(self: *CpuCache) void {
        self.valid = @splat(0);
        self.lru = @splat(0);
    }

    inline fn entryIndex(addr: u32) usize {
        return @intCast((addr >> 4) & 0x3F);
    }

    inline fn tagValue(addr: u32) u32 {
        return (addr >> 10) & 0x7FFFF;
    }

    inline fn ramOffset(way: usize, entry: usize, line_offset: usize) usize {
        return (way * 1024) + (entry * 16) + line_offset;
    }

    inline fn isValid(self: *const CpuCache, way: usize, entry: usize) bool {
        return ((self.valid[way] >> @as(u6, @intCast(entry))) & 1) != 0;
    }

    inline fn setValid(self: *CpuCache, way: usize, entry: usize, v: bool) void {
        const bit = @as(u64, 1) << @as(u6, @intCast(entry));
        if (v) {
            self.valid[way] |= bit;
        } else {
            self.valid[way] &= ~bit;
        }
    }

    inline fn startWay(self: *const CpuCache) usize {
        return if (self.ccr.two_way_mode) 2 else 0;
    }

    fn findWay(self: *const CpuCache, entry: usize, tag: u32) ?usize {
        const start = self.startWay();
        var way: usize = start;
        while (way < 4) : (way += 1) {
            if (self.isValid(way, entry) and self.tags[way][entry] == tag) {
                return way;
            }
        }
        return null;
    }

    fn updateLru(self: *CpuCache, entry: usize, way: usize) void {
        switch (way) {
            0 => self.lru[entry] &= 0b000111,
            1 => self.lru[entry] = (self.lru[entry] & 0b111001) | 0b100000,
            2 => self.lru[entry] = (self.lru[entry] & 0b111110) | 0b010100,
            3 => self.lru[entry] |= 0b001011,
            else => unreachable,
        }
    }

    fn selectReplacementWay(self: *const CpuCache, entry: usize) usize {
        const l = self.lru[entry];
        if (self.ccr.two_way_mode) {
            return if ((l & 0b000001) != 0) 2 else 3;
        }
        if ((l & 0b111000) == 0b111000) return 0;
        if ((l & 0b100110) == 0b000110) return 1;
        if ((l & 0b010101) == 0b000001) return 2;
        if ((l & 0b001011) == 0b000000) return 3;
        return 0;
    }

    pub fn read8(self: *CpuCache, addr: u32) ?u8 {
        if (!self.ccr.cache_enabled) return null;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return null;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xF));
        return self.ram[off];
    }

    pub fn read16(self: *CpuCache, addr: u32) ?u16 {
        if (!self.ccr.cache_enabled) return null;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return null;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xE));
        return std.mem.readInt(u16, self.ram[off..][0..2], .big);
    }

    pub fn read32(self: *CpuCache, addr: u32) ?u32 {
        if (!self.ccr.cache_enabled) return null;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return null;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xC));
        return std.mem.readInt(u32, self.ram[off..][0..4], .big);
    }

    pub fn write8(self: *CpuCache, addr: u32, value: u8) void {
        if (!self.ccr.cache_enabled) return;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xF));
        self.ram[off] = value;
    }

    pub fn write16(self: *CpuCache, addr: u32, value: u16) void {
        if (!self.ccr.cache_enabled) return;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xE));
        std.mem.writeInt(u16, self.ram[off..][0..2], value, .big);
    }

    pub fn write32(self: *CpuCache, addr: u32, value: u32) void {
        if (!self.ccr.cache_enabled) return;
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.findWay(entry, tag) orelse return;
        self.updateLru(entry, way);
        const off = ramOffset(way, entry, @intCast(addr & 0xC));
        std.mem.writeInt(u32, self.ram[off..][0..4], value, .big);
    }

    pub fn replaceLine(self: *CpuCache, addr: u32, line: [16]u8, is_instruction: bool) void {
        if (!self.ccr.cache_enabled) return;
        if (is_instruction and self.ccr.disable_instruction_replacement) return;
        if (!is_instruction and self.ccr.disable_data_replacement) return;

        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        const way = self.selectReplacementWay(entry);
        self.tags[way][entry] = tag;
        self.setValid(way, entry, true);
        const off = ramOffset(way, entry, 0);
        @memcpy(self.ram[off..][0..16], &line);
        self.updateLru(entry, way);
    }

    pub fn associativePurge(self: *CpuCache, addr: u32) void {
        const entry = entryIndex(addr);
        const tag = tagValue(addr);
        var way = self.startWay();
        while (way < 4) : (way += 1) {
            if (self.isValid(way, entry) and self.tags[way][entry] == tag) {
                self.setValid(way, entry, false);
            }
        }
    }

    pub fn readAddressArray(self: *const CpuCache, addr: u32) u32 {
        const way: usize = self.ccr.way;
        const entry = entryIndex(addr);
        const valid_bit: u32 = @intFromBool(self.isValid(way, entry));
        return (self.tags[way][entry] << 10) |
            (@as(u32, self.lru[entry]) << 4) |
            (valid_bit << 2);
    }

    pub fn writeAddressArray(self: *CpuCache, addr: u32, value: u32) void {
        const way: usize = self.ccr.way;
        const entry = entryIndex(addr);
        self.tags[way][entry] = (value >> 10) & 0x7FFFF;
        self.lru[entry] = @truncate((value >> 4) & 0x3F);
        self.setValid(way, entry, (value & 0x04) != 0);
    }

    pub fn readDataArray8(self: *const CpuCache, addr: u32) u8 {
        return self.ram[addr & 0xFFF];
    }

    pub fn readDataArray16(self: *const CpuCache, addr: u32) u16 {
        const off: usize = @intCast(addr & 0xFFE);
        return std.mem.readInt(u16, self.ram[off..][0..2], .big);
    }

    pub fn readDataArray32(self: *const CpuCache, addr: u32) u32 {
        const off: usize = @intCast(addr & 0xFFC);
        return std.mem.readInt(u32, self.ram[off..][0..4], .big);
    }

    pub fn writeDataArray8(self: *CpuCache, addr: u32, value: u8) void {
        self.ram[addr & 0xFFF] = value;
    }

    pub fn writeDataArray16(self: *CpuCache, addr: u32, value: u16) void {
        const off: usize = @intCast(addr & 0xFFE);
        std.mem.writeInt(u16, self.ram[off..][0..2], value, .big);
    }

    pub fn writeDataArray32(self: *CpuCache, addr: u32, value: u32) void {
        const off: usize = @intCast(addr & 0xFFC);
        std.mem.writeInt(u32, self.ram[off..][0..4], value, .big);
    }
};

test "cache 4-way fill, hit, miss, and pseudo-LRU eviction" {
    const t = std.testing;
    var cache = CpuCache{};
    _ = cache.ccr.write(0x01); // Enable 4-way cache.

    const makeLine = struct {
        fn f(seed: u8) [16]u8 {
            var line: [16]u8 = undefined;
            for (&line, 0..) |*b, i| {
                b.* = seed +% @as(u8, @intCast(i));
            }
            return line;
        }
    }.f;

    // 4 distinct tags mapping to entry 0.
    const a0: u32 = 0x0000_0000;
    const a1: u32 = 0x0000_0400;
    const a2: u32 = 0x0000_0800;
    const a3: u32 = 0x0000_0C00;
    const a4: u32 = 0x0000_1000;

    try t.expectEqual(@as(?u32, null), cache.read32(a0));
    cache.replaceLine(a0, makeLine(0x10), false);
    cache.replaceLine(a1, makeLine(0x20), false);
    cache.replaceLine(a2, makeLine(0x30), false);
    cache.replaceLine(a3, makeLine(0x40), false);

    // All 4 ways should hit.
    try t.expectEqual(@as(?u8, 0x10), cache.read8(a0));
    try t.expectEqual(@as(?u8, 0x20), cache.read8(a1));
    try t.expectEqual(@as(?u8, 0x30), cache.read8(a2));
    try t.expectEqual(@as(?u8, 0x40), cache.read8(a3));

    // Touch a0, a1, a2 so a3 (way 0) becomes least-recently used.
    _ = cache.read8(a0);
    _ = cache.read8(a1);
    _ = cache.read8(a2);

    // Replace with a4: should evict a3, keeping a0/a1/a2.
    cache.replaceLine(a4, makeLine(0x50), false);
    try t.expectEqual(@as(?u8, null), cache.read8(a3));
    try t.expectEqual(@as(?u8, 0x10), cache.read8(a0));
    try t.expectEqual(@as(?u8, 0x20), cache.read8(a1));
    try t.expectEqual(@as(?u8, 0x30), cache.read8(a2));
    try t.expectEqual(@as(?u8, 0x50), cache.read8(a4));
}

test "cache 2-way mode preserves ways 0-1 as scratchpad RAM" {
    const t = std.testing;
    var cache = CpuCache{};
    _ = cache.ccr.write(0x09); // CE | TW (2-way mode).

    // Write to way 0 and way 1 via data array.
    cache.writeDataArray32(0xC000_0000, 0xDEAD_BEEF);
    cache.writeDataArray32(0xC000_0400, 0xCAFE_BABE);

    // Fill 4 lines at entry 0 in 2-way mode (only ways 2 and 3 may be used).
    const line: [16]u8 = @splat(0xAA);
    cache.replaceLine(0x0000_0000, line, false);
    cache.replaceLine(0x0000_0400, line, false);
    cache.replaceLine(0x0000_0800, line, false);
    cache.replaceLine(0x0000_0C00, line, false);

    // Scratchpad RAM in ways 0 and 1 must be untouched.
    try t.expectEqual(@as(u32, 0xDEAD_BEEF), cache.readDataArray32(0xC000_0000));
    try t.expectEqual(@as(u32, 0xCAFE_BABE), cache.readDataArray32(0xC000_0400));

    // Only the last 2 lines (0x800 and 0xC00) remain cached.
    try t.expectEqual(@as(?u8, null), cache.read8(0x0000_0000));
    try t.expectEqual(@as(?u8, null), cache.read8(0x0000_0400));
    try t.expectEqual(@as(?u8, 0xAA), cache.read8(0x0000_0800));
    try t.expectEqual(@as(?u8, 0xAA), cache.read8(0x0000_0C00));
}

test "cache write-through updates hits and ignores misses" {
    const t = std.testing;
    var cache = CpuCache{};
    _ = cache.ccr.write(0x01);

    cache.write32(0x0000_0000, 0x1122_3344);
    try t.expectEqual(@as(?u32, null), cache.read32(0x0000_0000));

    cache.replaceLine(0x0000_0000, @as([16]u8, @splat(0)), false);
    cache.write16(0x0000_0002, 0xABCD);
    cache.write8(0x0000_0004, 0x55);
    try t.expectEqual(@as(?u16, 0xABCD), cache.read16(0x0000_0002));
    try t.expectEqual(@as(?u8, 0x55), cache.read8(0x0000_0004));
}

test "cache associative purge, CCR purge, and address array access" {
    const t = std.testing;
    var cache = CpuCache{};
    _ = cache.ccr.write(0x01);

    cache.replaceLine(0x0000_0000, @as([16]u8, @splat(1)), false);
    cache.replaceLine(0x0000_0400, @as([16]u8, @splat(2)), false);
    try t.expectEqual(@as(?u8, 1), cache.read8(0x0000_0000));

    cache.associativePurge(0x0000_0000);
    try t.expectEqual(@as(?u8, null), cache.read8(0x0000_0000));
    try t.expectEqual(@as(?u8, 2), cache.read8(0x0000_0400));

    // CCR bit 4 requests purge; reads back as 0.
    try t.expect(cache.ccr.write(0x11));
    try t.expectEqual(@as(u8, 0x01), cache.ccr.read());
    cache.purge();
    try t.expectEqual(@as(?u8, null), cache.read8(0x0000_0400));

    // Direct address array write/read for way 2.
    _ = cache.ccr.write(0x81); // way = 2, CE = 1
    cache.writeAddressArray(0x6000_0050, (0x123 << 10) | (0b010101 << 4) | 0x04);
    const aa = cache.readAddressArray(0x6000_0050);
    try t.expectEqual(@as(u32, (0x123 << 10) | (0b010101 << 4) | 0x04), aa);
}
