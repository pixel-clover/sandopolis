const std = @import("std");
const platform = @import("platform.zig");
const AudioOutput = @import("audio/output.zig").AudioOutput;
const FrontendConfig = @import("frontend/config.zig").FrontendConfig;
const FontFace = @import("frontend/config.zig").FontFace;
const VideoAspectMode = @import("frontend/config.zig").VideoAspectMode;
const VideoScaleMode = @import("frontend/config.zig").VideoScaleMode;
const InputBindings = @import("input/mapping.zig");

pub const Result = struct {
    frontend: FrontendConfig,
    bindings: InputBindings.Bindings,
};

/// Load both frontend config and input bindings from the unified config file.
/// If the file doesn't exist, returns defaults for both.
pub fn load(allocator: std.mem.Allocator, path: []const u8) !Result {
    var frontend = FrontendConfig{};
    var bindings = InputBindings.Bindings.defaults();

    const file = platform.cwd().openFile(path, .{}) catch |err| switch (err) {
        error.FileNotFound => return .{ .frontend = frontend, .bindings = bindings },
        else => return err,
    };
    defer file.close();

    const contents = try file.readToEndAlloc(allocator, 256 * 1024);
    defer allocator.free(contents);

    var iter = std.mem.splitScalar(u8, contents, '\n');
    while (iter.next()) |raw_line| {
        const line = trimLine(raw_line);
        if (line.len == 0) continue;

        if (std.mem.startsWith(u8, line, "keyboard.") or
            std.mem.startsWith(u8, line, "gamepad.") or
            std.mem.startsWith(u8, line, "hotkey.") or
            std.mem.startsWith(u8, line, "controller.") or
            std.mem.startsWith(u8, line, "analog."))
        {
            bindings.applyConfigLine(line);
            continue;
        }

        parseFrontendLine(&frontend, line);
    }

    return .{ .frontend = frontend, .bindings = bindings };
}

/// Save both frontend config and input bindings to the unified config file.
pub fn save(
    frontend: *const FrontendConfig,
    bindings: *const InputBindings.Bindings,
    path: []const u8,
) !void {
    const file = try platform.cwd().createFile(path, .{ .truncate = true });
    defer file.close();

    var buf: [4096]u8 = undefined;
    var writer = file.writer(&buf);
    const w = &writer.interface;

    try w.writeAll("# Sandopolis configuration\n");
    try w.writeAll("# Delete this file to reset all settings to defaults.\n\n");

    try w.writeAll("# Video\n");
    try w.print("video.aspect = {s}\n", .{frontend.video_aspect_mode.configValue()});
    try w.print("video.scale = {s}\n", .{frontend.video_scale_mode.configValue()});
    try w.writeAll("\n# Audio\n");
    try w.print("audio.mode = {s}\n", .{frontend.audio_render_mode.name()});
    try w.print("audio.queue_ms = {d}\n", .{frontend.audio_queue_ms});
    try w.print("font_face = {s}\n", .{frontend.font_face.name()});
    try w.print("psg_volume = {d}\n", .{frontend.psg_volume});
    try w.print("eq_enabled = {s}\n", .{if (frontend.eq_enabled) "true" else "false"});
    try w.print("eq_low = {d}\n", .{frontend.eq_low});
    try w.print("eq_mid = {d}\n", .{frontend.eq_mid});
    try w.print("eq_high = {d}\n", .{frontend.eq_high});

    const bios_entries = [_]struct { key: []const u8, path: []const u8 }{
        .{ .key = "segacd.bios_us", .path = frontend.segacd_bios_us.slice() },
        .{ .key = "segacd.bios_eu", .path = frontend.segacd_bios_eu.slice() },
        .{ .key = "segacd.bios_jp", .path = frontend.segacd_bios_jp.slice() },
        .{ .key = "s32x.bios_g", .path = frontend.s32x_bios_g.slice() },
        .{ .key = "s32x.bios_m", .path = frontend.s32x_bios_m.slice() },
        .{ .key = "s32x.bios_s", .path = frontend.s32x_bios_s.slice() },
    };
    var wrote_bios_header = false;
    for (bios_entries) |entry| {
        if (entry.path.len == 0) continue;
        if (!wrote_bios_header) {
            try w.writeAll("\n# BIOS\n");
            wrote_bios_header = true;
        }
        try w.print("{s} = {s}\n", .{ entry.key, entry.path });
    }

    if (frontend.last_open_dir.len > 0) {
        try w.print("\nlast_open_dir = {s}\n", .{frontend.last_open_dir.slice()});
    }

    if (frontend.recent_rom_count > 0) {
        try w.writeAll("\n# Recent ROMs\n");
        for (0..frontend.recent_rom_count) |i| {
            try w.print("recent_rom = {s}\n", .{frontend.recentRom(i)});
        }
    }

    try w.writeByte('\n');

    try bindings.writeContents(w);

    try w.flush();
}

fn trimLine(raw: []const u8) []const u8 {
    const line = std.mem.trim(u8, raw, " \t\r");
    if (line.len == 0) return "";
    if (line[0] == '#' or line[0] == ';') return "";
    return line;
}

fn parseFrontendLine(config: *FrontendConfig, line: []const u8) void {
    const eq_pos = std.mem.indexOfScalar(u8, line, '=') orelse return;
    const key = std.mem.trim(u8, line[0..eq_pos], " \t");
    const value = std.mem.trim(u8, line[eq_pos + 1 ..], " \t");

    if (std.mem.eql(u8, key, "video.aspect") or std.mem.eql(u8, key, "video_aspect")) {
        config.video_aspect_mode = VideoAspectMode.parse(value) catch return;
    } else if (std.mem.eql(u8, key, "video.scale") or std.mem.eql(u8, key, "video_scale")) {
        config.video_scale_mode = VideoScaleMode.parse(value) catch return;
    } else if (std.mem.eql(u8, key, "audio.mode") or std.mem.eql(u8, key, "audio_mode") or std.mem.eql(u8, key, "audio_render_mode")) {
        config.audio_render_mode = AudioOutput.RenderMode.parse(value) catch return;
    } else if (std.mem.eql(u8, key, "audio.queue_ms") or std.mem.eql(u8, key, "audio_queue_ms")) {
        const parsed = std.fmt.parseUnsigned(u16, value, 10) catch return;
        config.audio_queue_ms = AudioOutput.clampQueueBudgetMs(parsed);
    } else if (std.mem.eql(u8, key, "font_face")) {
        config.font_face = FontFace.parse(value) catch return;
    } else if (std.mem.eql(u8, key, "psg_volume")) {
        const parsed = std.fmt.parseUnsigned(u8, value, 10) catch return;
        config.psg_volume = @min(parsed, 200);
    } else if (std.mem.eql(u8, key, "eq_enabled")) {
        config.eq_enabled = std.ascii.eqlIgnoreCase(value, "true") or std.mem.eql(u8, value, "1");
    } else if (std.mem.eql(u8, key, "eq_low")) {
        config.eq_low = std.fmt.parseUnsigned(u8, value, 10) catch return;
    } else if (std.mem.eql(u8, key, "eq_mid")) {
        config.eq_mid = std.fmt.parseUnsigned(u8, value, 10) catch return;
    } else if (std.mem.eql(u8, key, "eq_high")) {
        config.eq_high = std.fmt.parseUnsigned(u8, value, 10) catch return;
    } else if (value.len == 0) {
        return;
    } else if (std.mem.eql(u8, key, "segacd.bios_us")) {
        config.segacd_bios_us.set(value);
    } else if (std.mem.eql(u8, key, "segacd.bios_eu")) {
        config.segacd_bios_eu.set(value);
    } else if (std.mem.eql(u8, key, "segacd.bios_jp")) {
        config.segacd_bios_jp.set(value);
    } else if (std.mem.eql(u8, key, "s32x.bios_g")) {
        config.s32x_bios_g.set(value);
    } else if (std.mem.eql(u8, key, "s32x.bios_m")) {
        config.s32x_bios_m.set(value);
    } else if (std.mem.eql(u8, key, "s32x.bios_s")) {
        config.s32x_bios_s.set(value);
    } else if (std.mem.eql(u8, key, "last_open_dir")) {
        config.last_open_dir.set(value);
    } else if (std.mem.eql(u8, key, "recent_rom")) {
        config.appendRecentRom(value);
    }
}

test "unified config round-trips whole-pixel scale and font face" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try (platform.Dir{ .d = tmp.dir }).realpathAlloc(allocator, ".");
    defer allocator.free(dir_path);
    const config_path = try std.fs.path.join(allocator, &.{ dir_path, "sandopolis.cfg" });
    defer allocator.free(config_path);

    var frontend = FrontendConfig{};
    frontend.video_scale_mode = .whole_pixels;
    frontend.font_face = .jbm_thin;
    frontend.audio_render_mode = .unfiltered_mix;
    frontend.audio_queue_ms = 80;

    const bindings = InputBindings.Bindings.defaults();
    try save(&frontend, &bindings, config_path);

    const loaded = try load(allocator, config_path);
    try std.testing.expectEqual(VideoScaleMode.whole_pixels, loaded.frontend.video_scale_mode);
    try std.testing.expectEqual(FontFace.jbm_thin, loaded.frontend.font_face);
    try std.testing.expectEqual(AudioOutput.RenderMode.unfiltered_mix, loaded.frontend.audio_render_mode);
    try std.testing.expectEqual(@as(u16, 80), loaded.frontend.audio_queue_ms);
}

test "unified config accepts legacy whole video-scale token" {
    var frontend = FrontendConfig{};
    parseFrontendLine(&frontend, "video.scale = whole");
    try std.testing.expectEqual(VideoScaleMode.whole_pixels, frontend.video_scale_mode);
}

test "unified config accepts legacy audio frontend keys" {
    var frontend = FrontendConfig{};
    parseFrontendLine(&frontend, "audio_mode = psg-only");
    parseFrontendLine(&frontend, "audio_queue_ms = 100");
    try std.testing.expectEqual(AudioOutput.RenderMode.psg_only, frontend.audio_render_mode);
    try std.testing.expectEqual(@as(u16, 100), frontend.audio_queue_ms);
}

test "unified config round-trips psg volume, eq, and bios paths" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try (platform.Dir{ .d = tmp.dir }).realpathAlloc(allocator, ".");
    defer allocator.free(dir_path);
    const config_path = try std.fs.path.join(allocator, &.{ dir_path, "sandopolis.cfg" });
    defer allocator.free(config_path);

    var frontend = FrontendConfig{};
    frontend.psg_volume = 80;
    frontend.eq_enabled = true;
    frontend.eq_low = 90;
    frontend.segacd_bios_us.set("bios/us.bin");
    frontend.s32x_bios_g.set("bios/g.bin");
    frontend.s32x_bios_m.set("bios/m.bin");
    frontend.s32x_bios_s.set("bios/s.bin");

    const bindings = InputBindings.Bindings.defaults();
    try save(&frontend, &bindings, config_path);

    const loaded = try load(allocator, config_path);
    try std.testing.expectEqual(@as(u8, 80), loaded.frontend.psg_volume);
    try std.testing.expect(loaded.frontend.eq_enabled);
    try std.testing.expectEqual(@as(u8, 90), loaded.frontend.eq_low);
    try std.testing.expectEqualStrings("bios/us.bin", loaded.frontend.segacd_bios_us.slice());
    try std.testing.expectEqualStrings("bios/g.bin", loaded.frontend.s32x_bios_g.slice());
    try std.testing.expectEqualStrings("bios/m.bin", loaded.frontend.s32x_bios_m.slice());
    try std.testing.expectEqualStrings("bios/s.bin", loaded.frontend.s32x_bios_s.slice());
    try std.testing.expectEqual(@as(usize, 0), loaded.frontend.segacd_bios_eu.len);
}
