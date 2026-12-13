const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const Io = @import("input/io.zig").Io;
const AudioOutput = @import("audio/output.zig").AudioOutput;
const state_file = @import("state_file.zig");
const scd_bios = @import("scd/bios.zig");
const s32x_bios = @import("s32x/bios.zig");
const system_detect = @import("system.zig");
const SystemMachine = @import("system_machine.zig").SystemMachine;

const allocator: std.mem.Allocator = if (builtin.target.cpu.arch == .wasm32)
    std.heap.wasm_allocator
else
    std.heap.page_allocator;
const version_cstr = std.fmt.comptimePrint("{s}", .{build_options.version});
const build_label_cstr = std.fmt.comptimePrint("Zig {s}", .{builtin.zig_version_string});
const git_ref_cstr = std.fmt.comptimePrint("{s}@{s}", .{ build_options.git_branch, build_options.git_hash });
const build_time_cstr = std.fmt.comptimePrint("{s}", .{build_options.build_time});

pub const std_options: std.Options = .{
    .log_level = .err,
    .logFn = wasmLogNoop,
};

fn wasmLogNoop(
    comptime _: std.log.Level,
    comptime _: @TypeOf(.enum_literal),
    comptime _: []const u8,
    _: anytype,
) void {}

const WasmEmulator = struct {
    machine: SystemMachine,
    audio: AudioOutput,
    snapshot: ?SystemMachine.Snapshot,
    audio_buffer: [8192]i16,
    audio_sample_count: usize,
    last_save_buf: ?[]u8,
    last_save_len: usize,
    frame_count: u64 = 0,
};

const WasmAudioSink = struct {
    buffer: *[8192]i16,
    count: *usize,

    pub fn consumeSamples(self: *WasmAudioSink, samples: []const i16) !void {
        const remaining = self.buffer.len - self.count.*;
        const n = @min(samples.len, remaining);
        @memcpy(self.buffer[self.count.*..][0..n], samples[0..n]);
        self.count.* += n;
    }
};

/// Sega CD BIOS images uploaded from JS; owned copies.
const WasmBiosStorage = struct {
    images: [3]?[]u8 = .{ null, null, null },
    set: SystemMachine.BiosSet = .{},

    fn store(self: *WasmBiosStorage, region: usize, bytes: []const u8) !void {
        try scd_bios.validate(bytes);
        const image = try allocator.dupe(u8, bytes);
        if (self.images[region]) |old| allocator.free(old);
        self.images[region] = image;
        self.set = .{ .us = self.images[0], .eu = self.images[1], .jp = self.images[2] };
    }
};

var wasm_bios: WasmBiosStorage = .{};

/// Register a Sega CD BIOS image. `region`: 0=US, 1=EU, 2=JP. Returns false
/// when the image is not a valid 128KB Sega BIOS.
export fn sandopolis_set_bios(region: u8, ptr: [*]const u8, len: usize) bool {
    if (region > 2 or len != 128 * 1024) return false;
    wasm_bios.store(region, ptr[0..len]) catch return false;
    return true;
}

/// True when at least one Sega CD BIOS image has been registered.
export fn sandopolis_has_bios() bool {
    return !wasm_bios.set.isEmpty();
}

const WasmS32xBiosStorage = struct {
    images: [3]?[]u8 = .{ null, null, null },
    set: ?SystemMachine.S32xBiosSet = null,

    fn store(self: *WasmS32xBiosStorage, slot: usize, bytes: []const u8) !void {
        const expected_len = switch (slot) {
            0 => s32x_bios.g_bios_size,
            1 => s32x_bios.m_bios_size,
            2 => s32x_bios.s_bios_size,
            else => return error.InvalidSlot,
        };
        if (bytes.len != expected_len) return error.BiosWrongSize;
        const image = try allocator.dupe(u8, bytes);
        if (self.images[slot]) |old| allocator.free(old);
        self.images[slot] = image;
        if (self.images[0] != null and self.images[1] != null and self.images[2] != null) {
            self.set = .{
                .g_bios = self.images[0].?,
                .m_bios = self.images[1].?,
                .s_bios = self.images[2].?,
            };
        }
    }

    fn asSetPtr(self: *const WasmS32xBiosStorage) ?*const SystemMachine.S32xBiosSet {
        return if (self.set) |*s| s else null;
    }
};

var wasm_s32x_bios: WasmS32xBiosStorage = .{};

/// Register a Sega 32X BIOS image. `slot`: 0=G (256B), 1=M (2KB), 2=S (1KB).
export fn sandopolis_set_32x_bios(slot: u8, ptr: [*]const u8, len: usize) bool {
    if (slot > 2) return false;
    wasm_s32x_bios.store(slot, ptr[0..len]) catch return false;
    return true;
}

/// True when all three Sega 32X BIOS images have been registered.
export fn sandopolis_has_32x_bios() bool {
    return wasm_s32x_bios.set != null;
}

fn finishWasmEmulator(machine: SystemMachine) WasmEmulator {
    var m = machine;
    if (m.asGenesis()) |g| g.reset();
    return .{
        .machine = m,
        .audio = AudioOutput.init(),
        .snapshot = null,
        .audio_buffer = @splat(0),
        .audio_sample_count = 0,
        .last_save_buf = null,
        .last_save_len = 0,
    };
}

/// Create a Sega CD emulator from a CUE sheet and its single BIN image.
/// The BIN allocation is consumed whether creation succeeds or fails.
export fn sandopolis_create_disc(cue_ptr: [*]const u8, cue_len: usize, bin_ptr: [*]u8, bin_len: usize) ?*WasmEmulator {
    const Disc = @import("scd/cdrom/reader.zig").Disc;
    const bin = bin_ptr[0..bin_len];
    var transferred = false;
    defer if (!transferred) allocator.free(bin);
    const cue: ?[]const u8 = if (cue_len == 0) null else cue_ptr[0..cue_len];
    const disc = Disc.fromOwnedMemory(allocator, cue, &.{bin}) catch return null;
    transferred = true;
    return createDiscEmulator(disc);
}

export fn sandopolis_create_chd(id: u32, size: u64) ?*WasmEmulator {
    const Disc = @import("scd/cdrom/reader.zig").Disc;
    const disc = Disc.openBrowserChd(allocator, id, size) catch return null;
    return createDiscEmulator(disc);
}

fn createDiscEmulator(disc: @import("scd/cdrom/reader.zig").Disc) ?*WasmEmulator {
    const machine = SystemMachine.initSegaCdFromDisc(allocator, disc, .{ .bios = &wasm_bios.set }) catch return null;
    const emu = allocator.create(WasmEmulator) catch {
        var m = machine;
        m.deinit(allocator);
        return null;
    };
    emu.* = finishWasmEmulator(machine);
    return emu;
}

fn initWasmEmulator(alloc: std.mem.Allocator, raw_bytes: []const u8, system_hint: u8) !WasmEmulator {
    // Use the system hint from JS if provided (e.g. from file extension);
    // fall back to content-based detection.
    const hint: ?system_detect.SystemType = switch (system_hint) {
        1 => .sms,
        2 => .gg,
        3 => .sg1000,
        4 => .segacd,
        5 => .s32x,
        else => null,
    };
    const machine = try SystemMachine.initFromRomBytesWithOptions(alloc, raw_bytes, hint, .{
        .bios = &wasm_bios.set,
        .s32x_bios = wasm_s32x_bios.asSetPtr(),
    });
    // Genesis boots through an explicit reset; SMS power-on state is the
    // init state and its runtime pointers bind lazily on the first frame.
    return finishWasmEmulator(machine);
}

export fn sandopolis_alloc(len: usize) ?[*]u8 {
    if (len == 0) return null;
    const slice = allocator.alloc(u8, len) catch return null;
    return slice.ptr;
}

export fn sandopolis_free(ptr: [*]u8, len: usize) void {
    allocator.free(ptr[0..len]);
}

/// Create an emulator instance. `system_hint`: 0=auto-detect, 1=SMS, 2=GG, 3=SG-1000, 4=Sega CD (.iso bytes).
export fn sandopolis_create(rom_ptr: [*]const u8, rom_len: usize, system_hint: u8) ?*WasmEmulator {
    const emu = allocator.create(WasmEmulator) catch return null;
    emu.* = initWasmEmulator(allocator, rom_ptr[0..rom_len], system_hint) catch {
        allocator.destroy(emu);
        return null;
    };
    return emu;
}

export fn sandopolis_destroy(emu: *WasmEmulator) void {
    if (emu.last_save_buf) |buf| allocator.free(buf);
    if (emu.snapshot) |*snap| snap.deinit(allocator);
    emu.machine.deinit(allocator);
    allocator.destroy(emu);
}

export fn sandopolis_run_frame(emu: *WasmEmulator) void {
    emu.machine.runFrame();
    emu.frame_count += 1;
}

export fn sandopolis_framebuffer_ptr(emu: *const WasmEmulator) [*]const u32 {
    return emu.machine.framebuffer().ptr;
}

export fn sandopolis_framebuffer_len(emu: *const WasmEmulator) usize {
    return emu.machine.framebuffer().len;
}

export fn sandopolis_screen_width(emu: *const WasmEmulator) u32 {
    return emu.machine.framebufferWidth();
}

export fn sandopolis_framebuffer_stride(emu: *const WasmEmulator) u32 {
    return emu.machine.framebufferStride();
}

export fn sandopolis_screen_height(emu: *const WasmEmulator) u32 {
    return emu.machine.screenHeight();
}

export fn sandopolis_set_button(emu: *WasmEmulator, port: u32, button: u16, pressed: bool) void {
    emu.machine.setButton(port, button, pressed);
}

export fn sandopolis_reset(emu: *WasmEmulator) void {
    emu.machine.softReset();
}

export fn sandopolis_is_pal(emu: *const WasmEmulator) bool {
    return emu.machine.palMode();
}

export fn sandopolis_audio_render(emu: *WasmEmulator) usize {
    emu.audio_sample_count = 0;
    if (emu.machine.audioZ80()) |z80| {
        const pending = emu.machine.takePendingAudio();
        var sink = WasmAudioSink{
            .buffer = &emu.audio_buffer,
            .count = &emu.audio_sample_count,
        };
        emu.audio.renderPending(pending, z80, emu.machine.palMode(), &sink) catch {};
    } else if (emu.machine.smsAudioBuffer()) |src| {
        // SMS audio is rendered during runFrame; copy from the SMS audio
        // buffer. audioBuffer() returns interleaved stereo i16 (L, R, ...).
        // audio_sample_count must match Genesis convention: total i16 count
        // (not stereo pairs), since JS reads this many elements.
        const n = @min(src.len, emu.audio_buffer.len);
        @memcpy(emu.audio_buffer[0..n], src[0..n]);
        emu.audio_sample_count = n;
    }
    return emu.audio_sample_count;
}

export fn sandopolis_audio_buffer_ptr(emu: *const WasmEmulator) [*]const i16 {
    return &emu.audio_buffer;
}

export fn sandopolis_set_audio_mode(emu: *WasmEmulator, mode: u8) void {
    // Audio render settings only affect the Genesis path; the SMS path
    // bypasses AudioOutput, so for SMS these are inert.
    emu.audio.setRenderMode(switch (mode) {
        1 => .ym_only,
        2 => .psg_only,
        3 => .unfiltered_mix,
        else => .normal,
    });
}

export fn sandopolis_get_audio_mode(emu: *const WasmEmulator) u8 {
    return switch (emu.audio.render_mode) {
        .normal => 0,
        .ym_only => 1,
        .psg_only => 2,
        .unfiltered_mix => 3,
    };
}

export fn sandopolis_set_psg_volume(emu: *WasmEmulator, percent: u8) void {
    emu.audio.setPsgVolume(percent);
}

export fn sandopolis_get_psg_volume(emu: *const WasmEmulator) u8 {
    return emu.audio.psg_volume_percent;
}

export fn sandopolis_set_eq_enabled(emu: *WasmEmulator, enabled: u8) void {
    emu.audio.setEqEnabled(enabled != 0);
}

export fn sandopolis_get_eq_enabled(emu: *const WasmEmulator) u8 {
    return if (emu.audio.eq_enabled) 1 else 0;
}

export fn sandopolis_set_eq_gains(emu: *WasmEmulator, low: f64, mid: f64, high: f64) void {
    emu.audio.setEqGains(low, mid, high);
}

export fn sandopolis_get_eq_low(emu: *const WasmEmulator) f64 {
    return emu.audio.eq_left.lg;
}

export fn sandopolis_get_eq_mid(emu: *const WasmEmulator) f64 {
    return emu.audio.eq_left.mg;
}

export fn sandopolis_get_eq_high(emu: *const WasmEmulator) f64 {
    return emu.audio.eq_left.hg;
}

export fn sandopolis_version_ptr() [*:0]const u8 {
    return version_cstr.ptr;
}

export fn sandopolis_version_len() usize {
    return version_cstr.len;
}

export fn sandopolis_build_label_ptr() [*:0]const u8 {
    return build_label_cstr.ptr;
}

export fn sandopolis_build_label_len() usize {
    return build_label_cstr.len;
}

export fn sandopolis_git_hash_ptr() [*:0]const u8 {
    return git_ref_cstr.ptr;
}

export fn sandopolis_git_hash_len() usize {
    return git_ref_cstr.len;
}

export fn sandopolis_build_time_ptr() [*:0]const u8 {
    return build_time_cstr.ptr;
}

export fn sandopolis_build_time_len() usize {
    return build_time_cstr.len;
}

export fn sandopolis_audio_sample_rate() u32 {
    return AudioOutput.output_rate;
}

export fn sandopolis_video_width() u32 {
    return SystemMachine.maxFramebufferWidth();
}

export fn sandopolis_save_state_version() u32 {
    return state_file.save_state_version;
}

export fn sandopolis_frame_count(emu: *const WasmEmulator) u32 {
    return @intCast(@min(emu.frame_count, std.math.maxInt(u32)));
}

export fn sandopolis_rom_size(emu: *const WasmEmulator) u32 {
    return @intCast(emu.machine.romSize());
}

export fn sandopolis_rom_title_ptr(emu: *const WasmEmulator) ?[*]const u8 {
    // SMS ROMs carry no title field; the facade reports null for them.
    const meta = emu.machine.romMetadata();
    return if (meta.title) |t| t.ptr else null;
}

export fn sandopolis_rom_title_len() u32 {
    return 0x30; // Fixed length in Genesis header (0x150..0x180)
}

export fn sandopolis_rom_checksum_valid(emu: *const WasmEmulator) bool {
    return emu.machine.romMetadata().checksum_valid;
}

export fn sandopolis_display_mode(emu: *const WasmEmulator) u32 {
    return emu.machine.displayModeFlags();
}

export fn sandopolis_system_type(emu: *const WasmEmulator) u32 {
    return switch (emu.machine.systemType()) {
        .genesis => 0,
        .sms => 1,
        .gg => 2,
        .sg1000 => 3,
        .segacd => 4,
        .s32x => 5,
    };
}

export fn sandopolis_set_controller_type(emu: *WasmEmulator, port: u32, ct: u8) void {
    // SMS has fixed 2-button controllers; controller types are Genesis-only.
    const genesis = emu.machine.asGenesis() orelse return;
    const controller_type: Io.ControllerType = switch (ct) {
        0 => .three_button,
        2 => .ea_4way_play,
        3 => .sega_mouse,
        else => .six_button,
    };
    genesis.setControllerType(@intCast(port), controller_type);
}

export fn sandopolis_get_controller_type(emu: *const WasmEmulator, port: u32) u8 {
    const genesis = emu.machine.asGenesisConst() orelse return 0;
    return switch (genesis.controllerType(@intCast(port))) {
        .three_button => 0,
        .six_button => 1,
        .ea_4way_play => 2,
        .sega_mouse => 3,
    };
}

export fn sandopolis_quick_save(emu: *WasmEmulator) bool {
    if (emu.snapshot) |*old| old.deinit(allocator);
    emu.snapshot = emu.machine.captureSnapshot(allocator) catch {
        emu.snapshot = null;
        return false;
    };
    return true;
}

export fn sandopolis_quick_load(emu: *WasmEmulator) bool {
    const snap = &(emu.snapshot orelse return false);
    emu.machine.restoreSnapshot(allocator, snap) catch return false;
    if (emu.machine.audioZ80()) |z80| {
        emu.audio.reset();
        emu.audio.syncYmStateFromZ80(z80);
    }
    return true;
}

export fn sandopolis_save_state(emu: *WasmEmulator) ?[*]u8 {
    if (emu.last_save_buf) |buf| allocator.free(buf);
    emu.last_save_buf = null;
    emu.last_save_len = 0;

    const buf = emu.machine.saveStateToBuffer(allocator) catch return null;
    emu.last_save_buf = buf;
    emu.last_save_len = buf.len;
    return buf.ptr;
}

export fn sandopolis_save_state_len(emu: *const WasmEmulator) usize {
    return emu.last_save_len;
}

export fn sandopolis_free_save_buffer(emu: *WasmEmulator) void {
    if (emu.last_save_buf) |buf| allocator.free(buf);
    emu.last_save_buf = null;
    emu.last_save_len = 0;
}

export fn sandopolis_load_state(emu: *WasmEmulator, ptr: [*]const u8, len: usize) bool {
    // The facade dispatches on the buffer's magic (and rebinds runtime
    // pointers after placement), so this can even switch system variants.
    emu.machine.loadStateFromBuffer(allocator, ptr[0..len]) catch return false;
    if (emu.machine.audioZ80()) |z80| {
        emu.audio.reset();
        emu.audio.syncYmStateFromZ80(z80);
    }
    return true;
}

export fn sandopolis_button_up() u16 {
    return Io.Button.Up;
}
export fn sandopolis_button_down() u16 {
    return Io.Button.Down;
}
export fn sandopolis_button_left() u16 {
    return Io.Button.Left;
}
export fn sandopolis_button_right() u16 {
    return Io.Button.Right;
}
export fn sandopolis_button_a() u16 {
    return Io.Button.A;
}
export fn sandopolis_button_b() u16 {
    return Io.Button.B;
}
export fn sandopolis_button_c() u16 {
    return Io.Button.C;
}
export fn sandopolis_button_start() u16 {
    return Io.Button.Start;
}
export fn sandopolis_button_x() u16 {
    return Io.Button.X;
}
export fn sandopolis_button_y() u16 {
    return Io.Button.Y;
}
export fn sandopolis_button_z() u16 {
    return Io.Button.Z;
}
export fn sandopolis_button_mode() u16 {
    return Io.Button.Mode;
}

fn makeGenesisRom(alloc: std.mem.Allocator, stack_pointer: u32, program_counter: u32, program: []const u8) ![]u8 {
    const rom_len = @max(@as(usize, 0x4000), 0x0200 + program.len);
    var rom = try alloc.alloc(u8, rom_len);
    @memset(rom, 0);
    @memcpy(rom[0x100..0x104], "SEGA");
    std.mem.writeInt(u32, rom[0..4], stack_pointer, .big);
    std.mem.writeInt(u32, rom[4..8], program_counter, .big);
    @memcpy(rom[0x0200 .. 0x0200 + program.len], program);
    return rom;
}

test "wasm emulator creation resets the machine before the first frame" {
    const test_allocator = std.testing.allocator;
    const rom = try makeGenesisRom(test_allocator, 0x00FF_FE00, 0x0000_0200, &[_]u8{
        0x4E, 0x71,
        0x4E, 0x71,
        0x60, 0xFC,
    });
    defer test_allocator.free(rom);

    var emu = try initWasmEmulator(test_allocator, rom, 0);
    defer emu.machine.deinit(test_allocator);

    const genesis = emu.machine.asGenesis().?;
    try std.testing.expectEqual(@as(@TypeOf(genesis.pending_frame_phase), .hard_reset), genesis.pending_frame_phase);
    try std.testing.expectEqual(@as(u32, 0x0000_0200), genesis.programCounter());

    const pc_before = genesis.programCounter();
    emu.machine.runFrame();
    try std.testing.expect(genesis.programCounter() != pc_before);
}

test "wasm accepts a Sega BIOS and preserves it after an invalid replacement" {
    const bytes = try std.testing.allocator.alloc(u8, 128 * 1024);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    defer {
        if (wasm_bios.images[0]) |image| allocator.free(image);
        wasm_bios = .{};
    }

    try std.testing.expect(!sandopolis_set_bios(0, bytes.ptr, bytes.len));

    @memcpy(bytes[0x100..0x104], "SEGA");
    try std.testing.expect(sandopolis_set_bios(0, bytes.ptr, bytes.len));
    @memset(bytes[0x100..0x104], 0);
    try std.testing.expect(!sandopolis_set_bios(0, bytes.ptr, bytes.len));
    try std.testing.expectEqualStrings("SEGA", wasm_bios.set.us.?[0x100..0x104]);
}

test "wasm framebuffer stride export reports the row stride independent of screen width" {
    const test_allocator = std.testing.allocator;
    const rom = try makeGenesisRom(test_allocator, 0x00FF_FE00, 0x0000_0200, &[_]u8{
        0x4E, 0x71,
        0x4E, 0x71,
        0x60, 0xFC,
    });
    defer test_allocator.free(rom);

    var emu = try initWasmEmulator(test_allocator, rom, 0);
    defer emu.machine.deinit(test_allocator);

    // The Genesis VDP boots in H32 (256-wide screen), but framebuffer rows
    // are always 320 pixels apart. Reading the framebuffer packed at
    // screen_width shears every row after the first.
    try std.testing.expectEqual(@as(u32, 256), sandopolis_screen_width(&emu));
    try std.testing.expectEqual(@as(u32, 320), sandopolis_framebuffer_stride(&emu));
}

test "wasm sms audio sample count returns interleaved i16 count not stereo pairs" {
    // Regression: the WASM SMS audio path previously returned n/2 (stereo pairs)
    // but JS reads audio_sample_count as individual i16 elements. This caused
    // half the audio data to be silently dropped on the web.
    const rom: [0x4000]u8 = @splat(0);
    var emu = try initWasmEmulator(std.testing.allocator, &rom, 1); // hint=1 (SMS)
    defer emu.machine.deinit(std.testing.allocator);

    emu.machine.runFrame();

    const sample_count = sandopolis_audio_render(&emu);

    // SMS audio buffer is interleaved stereo (L, R, L, R, ...) so the
    // count must be even (matching the total i16 elements, not pairs).
    try std.testing.expect(sample_count > 0);
    try std.testing.expect(sample_count % 2 == 0);

    const buf = emu.machine.smsAudioBuffer().?;
    try std.testing.expectEqual(buf.len, sample_count);
}
