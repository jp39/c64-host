const std = @import("std");
const c = @import("c.zig").c;
const dynamic = @import("dynamic.zig");
const Frame = @import("frame.zig").Frame;
const Audio = @import("audio.zig").Audio;
const Player = @import("mechanical_sound.zig").Player;
const Viewer = @import("viewer.zig").Viewer;

const SetPort = @TypeOf(&c.retro_set_controller_port_device);
const Keyboard = c.retro_keyboard_callback;
const DiskControl = c.retro_disk_control_callback;
const sdcard = @import("sdcard.zig");
const SdcardApi = struct {
    media_changed: *const fn () callconv(.c) void,
    select: *const fn (c_int) callconv(.c) c_int,
    failed: *const fn () callconv(.c) c_int,
};
const ModemApi = struct {
    attach: *const fn (c_int) callconv(.c) c_int,
    failed: *const fn () callconv(.c) c_int,
};

// Header-derived function types keep our dynamically loaded ABI checked by
// the compiler without linking the executable against a particular core.
const Api = struct {
    library: std.DynLib,
    retro_api_version: @TypeOf(&c.retro_api_version),
    retro_set_environment: @TypeOf(&c.retro_set_environment),
    retro_set_video_refresh: @TypeOf(&c.retro_set_video_refresh),
    retro_set_audio_sample: @TypeOf(&c.retro_set_audio_sample),
    retro_set_audio_sample_batch: @TypeOf(&c.retro_set_audio_sample_batch),
    retro_set_input_poll: @TypeOf(&c.retro_set_input_poll),
    retro_set_input_state: @TypeOf(&c.retro_set_input_state),
    retro_init: @TypeOf(&c.retro_init),
    retro_deinit: @TypeOf(&c.retro_deinit),
    retro_load_game: @TypeOf(&c.retro_load_game),
    retro_unload_game: @TypeOf(&c.retro_unload_game),
    retro_get_system_info: @TypeOf(&c.retro_get_system_info),
    retro_get_system_av_info: @TypeOf(&c.retro_get_system_av_info),
    retro_set_controller_port_device: SetPort,
    retro_run: @TypeOf(&c.retro_run),
    retro_reset: @TypeOf(&c.retro_reset),
    retro_c64_host_sid_mode: *const fn (c_int) callconv(.c) c_int,
};

// Libretro callbacks have no user-data pointer. Allow one core per process,
// and keep its address stable until all native callbacks have stopped.
var active: ?*Core = null;

pub const Core = struct {
    allocator: std.mem.Allocator,
    strings: std.mem.Allocator,
    api: Api,
    viewer: *Viewer,
    clock: *std.time.Timer,
    options: std.StringHashMap([:0]const u8),
    system_dir: [:0]const u8,
    save_dir: [:0]const u8,
    assets_dir: [:0]const u8,
    // Borrowed latest view; history owns the pixels.
    frame: Frame = .{},
    history: @import("history.zig").History = .{},
    audio: Audio = .{},
    keysound: Player = .{},
    joysound: Player = .{},
    powersound: Player = .{},
    sound_powered: bool = false,
    pixel_format: c_uint = 0,
    av: c.retro_system_av_info = std.mem.zeroes(c.retro_system_av_info),
    keyboard: Keyboard = std.mem.zeroes(Keyboard),
    disks: DiskControl = std.mem.zeroes(DiskControl),
    keys: [512]bool = @splat(false),
    pads: [2]u16 = .{ 0, 0 },
    firmware: @import("firmware.zig").Firmware = .stock,
    options_dirty: bool = false,
    quit: bool = false,
    failed: ?anyerror = null,
    initialized: bool = false,
    loaded: bool = false,
    modem_api: ?ModemApi = null,
    card: ?sdcard.Drive = null,
    card_api: ?SdcardApi = null,
    drive: sdcard.Device = .@"1541",
    expected_ejected: ?bool = null,
    reset_frames: u8 = 0,
    video_frames: u64 = 0,
    audio_frames: u64 = 0,
    duplicate_frames: u64 = 0,
    unknown: std.AutoHashMap(c_uint, void),

    pub fn init(
        allocator: std.mem.Allocator,
        strings: std.mem.Allocator,
        path: []const u8,
        system_dir: []const u8,
        save_dir: []const u8,
        viewer: *Viewer,
        clock: *std.time.Timer,
    ) !Core {
        var api = try dynamic.open(Api, path);
        errdefer api.library.close();

        return .{
            .allocator = allocator,
            .strings = strings,
            .api = api,
            .viewer = viewer,
            .clock = clock,
            .options = std.StringHashMap([:0]const u8).init(allocator),
            .unknown = std.AutoHashMap(c_uint, void).init(allocator),
            .system_dir = try absoluteZ(strings, system_dir),
            .save_dir = try absoluteZ(strings, save_dir),
            .assets_dir = try absoluteZ(
                strings,
                std.fs.path.dirname(path) orelse ".",
            ),
        };
    }

    pub fn start(self: *Core) !void {
        if (active != null) return error.CoreAlreadyActive;
        active = self;
        if (self.api.retro_api_version() != c.RETRO_API_VERSION) {
            return error.UnsupportedLibretroAbi;
        }

        // Install callbacks before initialization: VICE negotiates options,
        // keyboard events, and disk functions during its startup calls.
        self.api.retro_set_environment(environmentCallback);
        self.api.retro_set_video_refresh(videoCallback);
        self.api.retro_set_audio_sample(audioCallback);
        self.api.retro_set_audio_sample_batch(audioBatchCallback);
        self.api.retro_set_input_poll(inputPollCallback);
        self.api.retro_set_input_state(inputStateCallback);
        // Explicitly initialize the switch for each host session.
        try self.setSidMode(.mirror);
        self.api.retro_init();
        self.initialized = true;
        if (self.firmware == .jiffydos and
            !self.options.contains("vice_jiffydos"))
        {
            return error.JiffyDosUnsupported;
        }

        var info: c.retro_system_info = undefined;
        self.api.retro_get_system_info(&info);
        std.log.info("Core: {s} {s}", .{
            info.library_name,
            info.library_version,
        });
        if (!self.api.retro_load_game(null)) return error.BootFailed;
        self.loaded = true;

        // VICE starts with disconnected controllers. Its joystick subclass
        // avoids the additional frontend hotkeys attached to a RetroPad.
        for (0..2) |port| {
            self.api.retro_set_controller_port_device(@intCast(port), 257);
        }
        self.api.retro_get_system_av_info(&self.av);
        if (self.failed) |err| return err;
    }

    pub fn setSidMode(
        self: *Core,
        mode: @import("protocol.zig").SidMode,
    ) !void {
        const dual: c_int = if (mode == .dual) 1 else 0;
        if (self.api.retro_c64_host_sid_mode(dual) != 0) {
            return error.SidModeFailed;
        }
    }

    pub fn attachSd2iec(
        self: *Core,
        core_path: []const u8,
    ) !void {
        const configure = self.api.library.lookup(
            *const fn (sdcard.Step, sdcard.Reset) callconv(.c) c_int,
            "retro_c64_host_sd2iec_configure",
        ) orelse return error.SdcardUnsupported;
        const select = self.api.library.lookup(
            @FieldType(SdcardApi, "select"),
            "retro_c64_host_sd2iec_select",
        ) orelse return error.SdcardUnsupported;
        const failed = self.api.library.lookup(
            @FieldType(SdcardApi, "failed"),
            "retro_c64_host_sd2iec_failed",
        ) orelse return error.SdcardUnsupported;
        const media_changed = self.api.library.lookup(
            @FieldType(SdcardApi, "media_changed"),
            "retro_c64_host_sd2iec_media_changed",
        ) orelse return error.SdcardUnsupported;
        var card = try sdcard.Drive.init(self.allocator, core_path);
        errdefer card.deinit(self.allocator);
        if (configure(card.step, card.reset) != 0)
            return error.SdcardConfigurationFailed;
        self.card = card;
        self.card_api = .{
            .select = select,
            .failed = failed,
            .media_changed = media_changed,
        };
    }

    pub fn selectDrive(self: *Core, device: sdcard.Device) !void {
        if (self.drive == device) return;
        const api = self.card_api orelse return error.SdcardUnavailable;
        if (api.select(if (device == .sd2iec) 1 else 0) != 0) {
            // A native mutation may have partially applied. Stop normally,
            // never retry or continue with an assumed equipment state.
            self.failed = error.DriveSwitchUncertain;
            return error.DriveSwitchUncertain;
        }
        self.drive = device;
    }

    pub fn attachModem(self: *Core, fd: c_int) !void {
        if (self.modem_api == null) {
            self.modem_api = .{
                .attach = self.api.library.lookup(
                    @FieldType(ModemApi, "attach"),
                    "c64_host_modem_attach",
                ) orelse return error.ModemUnsupported,
                .failed = self.api.library.lookup(
                    @FieldType(ModemApi, "failed"),
                    "c64_host_modem_failed",
                ) orelse return error.ModemUnsupported,
            };
        }
        if (self.modem_api.?.attach(fd) != 0) {
            return error.ModemConfigurationFailed;
        }
    }

    pub fn modemFailed(self: *Core) bool {
        const api = self.modem_api orelse return true;
        return api.failed() != 0;
    }

    pub fn run(self: *Core) !void {
        if (self.failed) |err| return err;
        self.api.retro_run();
        if (self.card_api) |api| {
            if (api.failed() != 0) return error.SdcardFailed;
        }
        if (self.failed) |err| return err;
        if (self.reset_frames > 0) {
            self.reset_frames -= 1;
            self.clearMedia();
        }
        // VICE's retro_reset path can reinsert an ejected slot. Restore the
        // host's eject intent after the core processes that deferred reset.
        if (self.expected_ejected == true) {
            if (!self.disks.get_eject_state.?()) try self.ejectFloppy();
        }
    }

    pub fn reset(self: *Core) !void {
        try self.setKeys(@splat(false));
        self.pads = .{ 0, 0 };
        if (self.disks.get_eject_state) |get| {
            self.expected_ejected = get();
        }
        self.api.retro_reset();
        // The pinned VICE core defers reset until the end of retro_run,
        // possibly its second initial frame. Suppress those old outputs.
        self.reset_frames = 2;
        self.clearMedia();
        try self.viewer.clearVideo();
        if (self.failed) |err| return err;
    }

    fn clearMedia(self: *Core) void {
        self.viewer.clearAudio();
        self.keysound.clear();
        self.joysound.clear();
        self.powersound.clear();
        self.frame = .{};
        self.history.clear();
        self.audio.next = 0;
        self.audio.count = 0;
        self.audio.end_ns = 0;
    }

    pub fn setKeys(self: *Core, desired: [512]bool) !void {
        const callback = self.keyboard.callback orelse
            return error.KeyboardUnavailable;

        // Release ordinary keys before modifiers. Press modifiers before
        // ordinary keys, preserving Shift and control-key semantics.
        for (0..300) |key| {
            if (self.keys[key] and !desired[key]) {
                callback(false, @intCast(key), 0, 0);
            }
        }
        for (300..512) |key| {
            if (self.keys[key] and !desired[key]) {
                callback(false, @intCast(key), 0, 0);
            }
        }
        for (300..512) |key| {
            if (!self.keys[key] and desired[key]) {
                callback(true, @intCast(key), 0, 0);
            }
        }
        for (0..300) |key| {
            if (!self.keys[key] and desired[key]) {
                callback(true, @intCast(key), 0, 0);
            }
        }
        self.keysound.transition(self.keys, desired);
        self.keys = desired;
    }

    pub fn setPad(self: *Core, pad: usize, desired: u16) void {
        const changed = self.pads[pad] ^ desired;
        for (0..16) |bit| {
            const mask = @as(u16, 1) << @intCast(bit);
            if (changed & mask != 0) {
                self.joysound.contact(desired & mask != 0, bit == 0);
            }
        }
        self.pads[pad] = desired;
    }

    pub fn powerOnSound(self: *Core) void {
        self.sound_powered = true;
        self.powersound.contact(true, false);
    }

    fn powerOffSound(self: *Core) !void {
        if (!self.sound_powered) return;
        self.sound_powered = false;
        if (self.powersound.samples.len == 0) return;
        self.powersound.clear();
        self.powersound.contact(false, false);
        self.viewer.clearAudio();
        const rate = self.audio.sample_rate;
        if (rate == 0 or self.viewer.muted) return;
        // Emulation and capture service have stopped. Play only the rocker
        // tail locally, not fictional future core samples in the audio ring.
        var pcm: [2048]i16 = undefined;
        var remaining = rate * 120 / 1000;
        while (remaining > 0) {
            const count: usize = @min(remaining, pcm.len / 2);
            const chunk = pcm[0 .. count * 2];
            @memset(chunk, 0);
            self.powersound.mix(chunk, rate);
            try self.viewer.audio(chunk.ptr, count);
            remaining -= @intCast(count);
        }
        try self.viewer.drainAudio();
    }

    pub fn ejectDisk(self: *Core) !void {
        if (self.drive == .sd2iec) {
            self.card.?.eject(self.allocator) catch |err| {
                self.failed = err;
                return err;
            };
            self.card_api.?.media_changed();
        } else {
            try self.ejectFloppy();
        }
    }

    fn ejectFloppy(self: *Core) !void {
        const eject = self.disks.set_eject_state orelse
            return error.DiskInterfaceUnavailable;

        // An empty VICE slot can report failure while becoming ejected.
        // Check the resulting state rather than that first return value.
        _ = eject(true);
        if (!self.disks.get_eject_state.?()) return error.DiskEjectFailed;
        self.expected_ejected = true;
    }

    pub fn insertDisk(
        self: *Core,
        path: [:0]const u8,
        readonly: bool,
    ) !void {
        const card_image = std.ascii.endsWithIgnoreCase(path, ".img");
        if (card_image != (self.drive == .sd2iec))
            return error.WrongMediaForDrive;
        try self.ejectDisk();
        if (card_image) {
            self.card.?.insert(self.allocator, path) catch |err| {
                if (err == error.SdcardMediaUncertain) self.failed = err;
                return err;
            };
            self.card_api.?.media_changed();
            return;
        }
        if (self.disks.get_num_images.?() == 0) {
            if (!self.disks.add_image_index.?()) return error.DiskSlotFailed;
        }

        const info: c.retro_game_info = .{
            .path = path,
            .data = null,
            .size = 0,
            .meta = null,
        };
        if (!self.disks.replace_image_index.?(0, &info)) {
            return error.DiskSelectFailed;
        }
        if (!self.disks.set_image_index.?(0)) return error.DiskSelectFailed;

        // Notify the core before its next frame so disk writes respect the
        // operator's protection setting. No emulation runs during this swap.
        try self.options.put(
            "vice_floppy_write_protection",
            if (readonly) "enabled" else "disabled",
        );
        self.options_dirty = true;
        if (!self.disks.set_eject_state.?(false)) {
            return error.DiskInsertFailed;
        }
        self.expected_ejected = false;
    }

    pub fn stop(self: *Core) void {
        // Unload content first so attached disks can flush normally. The
        // initialized/loaded flags also make partial-startup cleanup safe.
        if (self.loaded) {
            self.setKeys(@splat(false)) catch {};
            self.pads = .{ 0, 0 };
            self.api.retro_unload_game();
            self.loaded = false;
            self.powerOffSound() catch |err| self.fail(err);
        }
        if (self.initialized) {
            self.api.retro_deinit();
            self.initialized = false;
        }
        if (active == self) active = null;
    }

    pub fn deinit(self: *Core) void {
        self.stop();
        self.history.deinit(self.allocator);
        self.audio.deinit(self.allocator);
        self.keysound.deinit(self.allocator);
        self.joysound.deinit(self.allocator);
        self.powersound.deinit(self.allocator);
        self.options.deinit();
        self.unknown.deinit();
        if (self.card) |*card| card.deinit(self.allocator);
        self.api.library.close();
    }

    fn fail(self: *Core, err: anyerror) void {
        // C callbacks cannot return Zig errors. Record the failure and let
        // the next main-thread check end emulation through normal cleanup.
        std.log.err("Core callback: {s}", .{@errorName(err)});
        self.failed = err;
        self.quit = true;
    }

    fn overrides(self: *const Core, key: []const u8) ?[:0]const u8 {
        if (std.mem.eql(u8, key, "vice_jiffydos")) {
            return if (self.firmware == .jiffydos) "enabled" else "disabled";
        }
        const values = .{
            .{ "vice_read_vicerc", "disabled" },
            .{ "vice_sid_extra", "0xd420" },
            .{ "vice_drive_true_emulation", "enabled" },
            .{ "vice_autostart", "disabled" },
            .{ "vice_autoloadwarp", "disabled" },
            .{ "vice_statusbar", "disabled" },
            .{ "vice_statusbar_startup", "disabled" },
            .{ "vice_statusbar_messages", "disabled" },
            .{ "vice_keyboard_keymap", "positional" },
            .{ "vice_physical_keyboard_pass_through", "enabled" },
            .{ "vice_joyport", "2" },
        };
        inline for (values) |entry| {
            if (std.mem.eql(u8, key, entry[0])) return entry[1];
        }
        return null;
    }

    fn readOptions(self: *Core, data: ?*anyopaque) !void {
        var variables: [*]const c.retro_variable = @ptrCast(@alignCast(data.?));
        while (variables[0].key != null) : (variables += 1) {
            const key = try self.strings.dupe(
                u8,
                std.mem.span(variables[0].key),
            );
            const description = std.mem.span(variables[0].value);

            // Legacy option descriptions are "Label; default|alternative".
            // Copy values into the session arena: the core may retain them.
            const separator = std.mem.indexOf(u8, description, "; ") orelse
                return error.InvalidOption;
            const rest = description[separator + 2 ..];
            const end = std.mem.indexOfScalar(u8, rest, '|') orelse rest.len;
            const value = self.overrides(key) orelse
                try self.strings.dupeZ(u8, rest[0..end]);
            try self.options.put(key, value);
        }
    }

    fn environment(
        self: *Core,
        command: c_uint,
        data: ?*anyopaque,
    ) !bool {
        switch (command) {
            c.RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY => {
                out([*c]const u8, data).* = self.system_dir.ptr;
            },
            c.RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY => {
                out([*c]const u8, data).* = self.save_dir.ptr;
            },
            c.RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY => {
                out([*c]const u8, data).* = self.assets_dir.ptr;
            },
            c.RETRO_ENVIRONMENT_GET_CAN_DUPE => out(bool, data).* = true,
            c.RETRO_ENVIRONMENT_SHUTDOWN => self.quit = true,
            c.RETRO_ENVIRONMENT_SET_PIXEL_FORMAT => {
                const format = out(c_uint, data).*;
                if (format > 2) return false;
                self.pixel_format = format;
            },
            c.RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK => {
                self.keyboard = out(Keyboard, data).*;
            },
            c.RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE => {
                self.disks = out(DiskControl, data).*;
            },
            c.RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE => {
                // The extended interface begins with the base struct's
                // function pointers. This host needs only those operations.
                self.disks = out(DiskControl, data).*;
            },
            c.RETRO_ENVIRONMENT_GET_VARIABLE => {
                const variable = out(c.retro_variable, data);
                const key = std.mem.span(variable.key);
                const value = self.options.get(key) orelse {
                    variable.value = null;
                    return false;
                };
                variable.value = value.ptr;
            },
            c.RETRO_ENVIRONMENT_SET_VARIABLES => try self.readOptions(data),
            c.RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE => {
                out(bool, data).* = self.options_dirty;
                self.options_dirty = false;
            },
            c.RETRO_ENVIRONMENT_GET_LOG_INTERFACE => {
                out(c.retro_log_callback, data).log = c.host_core_log;
            },
            c.RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO => {
                self.av = out(c.retro_system_av_info, data).*;
            },
            c.RETRO_ENVIRONMENT_SET_GEOMETRY => {
                self.av.geometry = out(c.retro_game_geometry, data).*;
            },
            c.RETRO_ENVIRONMENT_GET_LANGUAGE,
            c.RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION,
            c.RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION,
            => out(c_uint, data).* = 0,
            c.RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION => {
                out(c_uint, data).* = 1;
            },
            c.RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE => {
                out(c_int, data).* = 3;
            },
            c.RETRO_ENVIRONMENT_SET_MESSAGE => {
                std.log.info("VICE: {s}", .{out(c.retro_message, data).msg});
            },
            c.RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME,
            c.RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS,
            c.RETRO_ENVIRONMENT_SET_CONTROLLER_INFO,
            c.RETRO_ENVIRONMENT_SET_MEMORY_MAPS,
            c.RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY,
            => {},
            else => {
                // Optional capabilities are negotiated, not assumed. Log
                // each declined command once instead of once per frame.
                if (!self.unknown.contains(command)) {
                    try self.unknown.put(command, {});
                    std.log.debug(
                        "Declining optional environment command {d}",
                        .{command},
                    );
                }
                return false;
            },
        }
        return true;
    }
};

fn absoluteZ(allocator: std.mem.Allocator, path: []const u8) ![:0]const u8 {
    const absolute = try std.fs.cwd().realpathAlloc(allocator, path);
    return allocator.dupeZ(u8, absolute);
}

/// The command determines the pointed-to C type. Callers must only use this
/// after matching that command; optional interfaces may pass a null pointer.
fn out(comptime T: type, data: ?*anyopaque) *T {
    return @ptrCast(@alignCast(data.?));
}

fn environmentCallback(
    command: c_uint,
    data: ?*anyopaque,
) callconv(.c) bool {
    const self = active.?;
    return self.environment(command, data) catch |err| {
        self.fail(err);
        return false;
    };
}

fn videoCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    const self = active.?;
    if (self.reset_frames > 0) {
        if (data != null) {
            self.video_frames += 1;
        } else self.duplicate_frames += 1;
        return;
    }
    if (data) |pixels| {
        self.frame = self.history.append(
            self.allocator,
            @ptrCast(pixels),
            width,
            height,
            pitch,
            self.pixel_format,
            self.clock.read(),
        ) catch |err| {
            self.fail(err);
            return;
        };
        self.video_frames += 1;
    } else {
        // A null video buffer means reuse the previous image, not clear it.
        self.duplicate_frames += 1;
    }
}

fn audioBatchCallback(data: [*c]const i16, frames: usize) callconv(.c) usize {
    const self = active.?;
    if (self.reset_frames > 0) {
        self.audio_frames += frames;
        return frames;
    }
    if (frames > 65536) {
        self.fail(error.InvalidAudioBatch);
        return 0;
    }
    // Capture the same room mix sent to SDL, even when playback is muted.
    // Never edit the core-owned buffer or allocate for acoustic voices.
    if (self.audio.sample_rate != 0) {
        const rate = self.av.timing.sample_rate;
        self.audio.configure(self.allocator, rate) catch |err| {
            self.fail(err);
            return 0;
        };
    }
    const end_ns = self.clock.read();
    var mixed: [2048]i16 = undefined;
    var offset: usize = 0;
    while (offset < frames) {
        const count: usize = @min(frames - offset, mixed.len / 2);
        const pcm = mixed[0 .. count * 2];
        @memcpy(pcm, data[offset * 2 ..][0..pcm.len]);
        const rate = self.audio.sample_rate;
        self.keysound.mix(pcm, rate);
        self.joysound.mix(pcm, rate);
        self.powersound.mix(pcm, rate);
        if (rate != 0) {
            // Split batches retain sample-duration timestamps: the final
            // chunk ends at the original batch end, not a new clock read.
            const trailing = (frames - offset - count) * std.time.ns_per_s /
                rate;
            self.audio.append(pcm, end_ns -| trailing);
        }
        self.viewer.audio(pcm.ptr, count) catch |err| {
            self.fail(err);
            return 0;
        };
        offset += count;
    }
    self.audio_frames += frames;
    return frames;
}

fn audioCallback(left: i16, right: i16) callconv(.c) void {
    // Compatibility fallback. VICE normally uses the batched callback.
    const samples = [_]i16{ left, right };
    _ = audioBatchCallback(&samples, 1);
}

fn inputPollCallback() callconv(.c) void {}

fn inputStateCallback(
    port: c_uint,
    device: c_uint,
    index: c_uint,
    button: c_uint,
) callconv(.c) i16 {
    _ = index;
    const self = active.?;
    const base_device = device & 255;

    if (base_device == c.RETRO_DEVICE_JOYPAD and port < 2 and button < 16) {
        const mask = @as(u16, 1) << @intCast(button);
        return @intFromBool((self.pads[port] & mask) != 0);
    }
    if (base_device == c.RETRO_DEVICE_KEYBOARD and button < self.keys.len) {
        return @intFromBool(self.keys[button]);
    }
    return 0;
}
