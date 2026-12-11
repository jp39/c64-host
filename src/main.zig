const std = @import("std");
const builtin = @import("builtin");
const c = @import("c.zig").c;
const Core = @import("core.zig").Core;
const Viewer = @import("viewer.zig").Viewer;
const Observations = @import("observations.zig").Observations;
const CaptureServer = @import("capture.zig").Server;
const screen_text = @import("screen_text.zig");
const script_module = @import("script.zig");
const Catalog = @import("disks.zig").Catalog;
const Controller = @import("live.zig").Controller;

// Signal handlers request shutdown only. Core and SDL cleanup stays on the
// main thread, outside the signal handler and native callbacks.
var interrupted = std.atomic.Value(bool).init(false);

fn onSignal(_: c_int) callconv(.c) void {
    interrupted.store(true, .monotonic);
}

const ActionLog = struct {
    op: script_module.Operation,
    scheduled_s: f64,
    applied_s: f64,
};

/// Script and live controllers share this main-thread driver surface.
/// Workers never call these native input, media, or reset methods.
const Driver = struct {
    core: *Core,
    writer: *Observations,
    allocator: std.mem.Allocator,
    output: []const u8,
    actions: std.ArrayList(ActionLog) = .empty,

    pub fn setKeys(self: *Driver, keys: [512]bool) !void {
        try self.core.setKeys(keys);
    }

    pub fn setPad(self: *Driver, pad: usize, state: u16) void {
        self.core.setPad(pad, state);
    }

    pub fn insertDisk(
        self: *Driver,
        path: [:0]const u8,
        readonly: bool,
    ) !void {
        try self.core.insertDisk(path, readonly);
    }

    pub fn selectDrive(
        self: *Driver,
        device: @import("sdcard.zig").Device,
    ) !void {
        try self.core.selectDrive(device);
    }

    pub fn setSidMode(
        self: *Driver,
        mode: @import("protocol.zig").SidMode,
    ) !void {
        try self.core.setSidMode(mode);
    }

    pub fn reset(self: *Driver) !void {
        try self.core.reset();
    }

    pub fn ejectDisk(self: *Driver) !void {
        try self.core.ejectDisk();
    }

    pub fn quit(self: *Driver) void {
        self.core.quit = true;
    }

    pub fn logAction(
        self: *Driver,
        op: script_module.Operation,
        scheduled: u64,
        applied: u64,
    ) !void {
        try self.actions.append(self.allocator, .{
            .op = op,
            .scheduled_s = asSeconds(scheduled),
            .applied_s = asSeconds(applied),
        });
    }

    pub fn observe(self: *Driver, name: []const u8) !void {
        const path = try std.fs.path.join(
            self.allocator,
            &.{ self.output, name },
        );
        defer self.allocator.free(path);

        // The worker receives a copy, not a pointer into VICE's framebuffer.
        try self.writer.submit(self.core.frame, path);
    }
};

const Arguments = struct {
    core: []const u8 = "",
    script: ?[]const u8 = null,
    socket: ?[]const u8 = null,
    text_charset: ?[]const u8 = null,
    disks: ?[]const u8 = null,
    storage_disks: ?[]const u8 = null,
    output: []const u8 = "",
    system_dir: []const u8 = "",
    save_dir: []const u8 = "",
    seconds: ?f64 = null,
    mute: bool = false,
    borderless: bool = false,
    commentary: bool = false,
    sound_dir: ?[]const u8 = null,
    keyboard_sound: ?[]const u8 = null,
    keyboard_enabled: bool = true,
    joystick_sound: bool = true,
    power_sound: bool = true,
    history_ms: u32 = @import("history.zig").default_ms,
    firmware: @import("firmware.zig").Firmware = .stock,
};

fn parseArguments(args: []const [:0]u8) !?Arguments {
    var result: Arguments = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const flag = args[i];
        if (std.mem.eql(u8, flag, "--help")) {
            std.debug.print(
                "Usage: c64-host [--core FILE] [--script FILE] " ++
                    "[--seconds N] [--output DIR] [--socket PATH] " ++
                    "[--disks DIR] [--storage-disks DIR] " ++
                    "[--system-dir DIR] [--save-dir DIR] " ++
                    "[--text-charset FILE] [--history-ms N] " ++
                    "[--firmware stock|jiffydos] [--mute] [--borderless] " ++
                    "[--commentary] " ++
                    "[--sound-dir DIR] " ++
                    "[--keyboard-sound WAV | --no-keyboard-sound] " ++
                    "[--no-joystick-sound] [--no-power-sound]\n",
                .{},
            );
            return null;
        }
        if (std.mem.eql(u8, flag, "--borderless")) {
            result.borderless = true;
            continue;
        }
        if (std.mem.eql(u8, flag, "--commentary")) {
            result.commentary = true;
            continue;
        }
        if (std.mem.eql(u8, flag, "--mute")) {
            result.mute = true;
            continue;
        }

        if (std.mem.eql(u8, flag, "--no-keyboard-sound")) {
            result.keyboard_enabled = false;
            continue;
        }

        if (std.mem.eql(u8, flag, "--no-joystick-sound")) {
            result.joystick_sound = false;
            continue;
        }
        if (std.mem.eql(u8, flag, "--no-power-sound")) {
            result.power_sound = false;
            continue;
        }

        // All remaining options take one value. Reject missing values before
        // opening SDL or loading a native core.
        if (i + 1 == args.len) return error.MissingArgument;
        i += 1;
        const value = args[i];
        if (std.mem.eql(u8, flag, "--core")) {
            result.core = value;
        } else if (std.mem.eql(u8, flag, "--script")) {
            result.script = value;
        } else if (std.mem.eql(u8, flag, "--disks")) {
            result.disks = value;
        } else if (std.mem.eql(u8, flag, "--storage-disks")) {
            result.storage_disks = value;
        } else if (std.mem.eql(u8, flag, "--disk-state")) {
            return error.RetiredDiskStateOption;
        } else if (std.mem.eql(u8, flag, "--socket")) {
            result.socket = value;
        } else if (std.mem.eql(u8, flag, "--text-charset")) {
            result.text_charset = value;
        } else if (std.mem.eql(u8, flag, "--history-ms")) {
            result.history_ms = try std.fmt.parseInt(u32, value, 10);
            if (result.history_ms == 0 or
                result.history_ms > @import("history.zig").max_ms)
                return error.InvalidHistoryWindow;
        } else if (std.mem.eql(u8, flag, "--firmware")) {
            result.firmware = std.meta.stringToEnum(
                @import("firmware.zig").Firmware,
                value,
            ) orelse return error.InvalidFirmware;
        } else if (std.mem.eql(u8, flag, "--system-dir")) {
            result.system_dir = value;
        } else if (std.mem.eql(u8, flag, "--save-dir")) {
            result.save_dir = value;
        } else if (std.mem.eql(u8, flag, "--output")) {
            result.output = value;
        } else if (std.mem.eql(u8, flag, "--sound-dir")) {
            result.sound_dir = value;
        } else if (std.mem.eql(u8, flag, "--keyboard-sound")) {
            result.keyboard_sound = value;
            result.keyboard_enabled = true;
        } else if (std.mem.eql(u8, flag, "--seconds")) {
            const duration = try std.fmt.parseFloat(f64, value);
            if (duration <= 0) return error.InvalidTime;
            _ = try script_module.seconds(duration);
            result.seconds = duration;
        } else {
            return error.UnknownArgument;
        }
    }

    return result;
}

fn asSeconds(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

fn millis(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

fn percentile(sorted: []const u64, fraction: f64) f64 {
    if (sorted.len == 0) return 0;

    const last: f64 = @floatFromInt(sorted.len - 1);
    const index: usize = @intFromFloat(last * fraction);
    return millis(sorted[index]);
}

const TimingSamples = struct {
    const capacity = 4096;
    samples: [capacity]u64 = undefined,
    count: usize = 0,
    next: usize = 0,
    maximum: u64 = 0,

    fn append(self: *TimingSamples, value: u64) void {
        self.samples[self.next] = value;
        self.next = (self.next + 1) % capacity;
        self.count = @min(self.count + 1, capacity);
        self.maximum = @max(self.maximum, value);
    }

    fn values(self: *TimingSamples) []u64 {
        return self.samples[0..self.count];
    }
};

test "timing samples wrap without losing the lifetime maximum" {
    var samples: TimingSamples = .{};
    try std.testing.expectEqual(@as(f64, 0), percentile(samples.values(), 1));
    samples.append(99999);
    for (0..TimingSamples.capacity * 3) |i| samples.append(i);
    try std.testing.expectEqual(TimingSamples.capacity, samples.count);
    try std.testing.expectEqual(@as(u64, 99999), samples.maximum);
    std.mem.sort(u64, samples.values(), {}, std.sort.asc(u64));
    try std.testing.expectEqual(
        @as(u64, TimingSamples.capacity * 2),
        samples.values()[0],
    );
    try std.testing.expectEqual(
        @as(u64, TimingSamples.capacity * 3 - 1),
        samples.values()[samples.count - 1],
    );
}

pub fn main() !void {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) {
        @compileError("Initial host targets Linux x86-64");
    }

    // Image jobs share the allocator with the main thread. Leak detection
    // remains enabled so error paths are checked during native testing.
    var debug_allocator: std.heap.DebugAllocator(.{
        .thread_safe = true,
    }) = .init;
    defer std.debug.assert(debug_allocator.deinit() == .ok);
    const allocator = debug_allocator.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    const options = (try parseArguments(args)) orelse return;
    try run(allocator, options);
}

fn readTextCharset(
    allocator: std.mem.Allocator,
    path: []const u8,
) !screen_text.Charset {
    const rom = try std.fs.cwd().readFileAlloc(
        allocator,
        path,
        screen_text.rom_size,
    );
    defer allocator.free(rom);
    return screen_text.Charset.fromRom(rom);
}

fn loadTextCharset(
    allocator: std.mem.Allocator,
    args: Arguments,
) !?screen_text.Charset {
    if (args.socket == null) {
        if (args.text_charset != null) return error.TextCharsetRequiresSocket;
        return null;
    }
    if (args.text_charset) |path| return try readTextCharset(allocator, path);

    // Installed licensed data is independent of the caller working directory.
    const executable = try std.fs.selfExeDirPathAlloc(allocator);
    defer allocator.free(executable);
    const path = try std.fs.path.resolve(allocator, &.{
        executable, "../share/c64-host/system/vice/chargen-901225-01.bin",
    });
    defer allocator.free(path);
    return readTextCharset(allocator, path) catch |err| {
        if (err != error.FileNotFound) return err;
        return null;
    };
}

fn loadMechanicalSounds(core: *Core, args: Arguments) !void {
    const sound = @import("mechanical_sound.zig");
    var arena = std.heap.ArenaAllocator.init(core.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const keyboard = if (args.sound_dir) |root|
        try std.fs.path.join(allocator, &.{ root, "keyboard.wav" })
    else
        null;
    const joystick = if (args.sound_dir) |root|
        try std.fs.path.join(allocator, &.{ root, "joystick.wav" })
    else
        null;
    const power = if (args.sound_dir) |root|
        try std.fs.path.join(allocator, &.{ root, "power.wav" })
    else
        null;
    const banks = [_]struct {
        player: *sound.Player,
        path: ?[]const u8,
        default: []const u8,
    }{
        .{
            .player = &core.keysound,
            .path = if (args.keyboard_enabled)
                args.keyboard_sound orelse keyboard
            else
                null,
            .default = keyboard orelse "",
        },
        .{
            .player = &core.joysound,
            .path = if (args.joystick_sound) joystick else null,
            .default = joystick orelse "",
        },
        .{
            .player = &core.powersound,
            .path = if (args.power_sound) power else null,
            .default = power orelse "",
        },
    };
    var missing = false;
    for (banks) |bank| {
        const path = bank.path orelse continue;
        bank.player.load(core.allocator, path) catch |err| {
            if (err != error.FileNotFound or
                !std.mem.eql(u8, path, bank.default)) return err;
            missing = true;
        };
    }
    if (missing) std.log.warn("Optional mechanical sounds missing " ++
        "from the configured sound directory", .{});
}

fn run(allocator: std.mem.Allocator, requested: Arguments) !void {
    // Configuration strings can outlive individual callbacks. Keep them in
    // an arena that is released only after the core and worker have stopped.
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const strings = arena.allocator();

    var args = requested;
    const paths = @import("paths.zig");
    const state = try paths.directory(
        strings,
        "XDG_STATE_HOME",
        ".local/state",
    );
    if (args.core.len == 0) {
        const executable = try std.fs.selfExeDirPathAlloc(strings);
        args.core = try std.fs.path.resolve(strings, &.{
            executable, "../lib/c64-host/vice_x64sc_libretro.so",
        });
    }
    if (args.sound_dir == null) {
        const executable = try std.fs.selfExeDirPathAlloc(strings);
        args.sound_dir = try std.fs.path.resolve(strings, &.{
            executable, "../share/c64-host/sounds",
        });
    }
    if (args.system_dir.len == 0) {
        const executable = try std.fs.selfExeDirPathAlloc(strings);
        args.system_dir = try std.fs.path.resolve(strings, &.{
            executable, "../share/c64-host/system",
        });
    }
    if (args.storage_disks == null and args.socket != null) {
        args.storage_disks = try std.fs.path.join(
            strings,
            &.{ state, "disks" },
        );
    }
    if (args.save_dir.len == 0) {
        args.save_dir = try std.fs.path.join(strings, &.{ state, "saves" });
    }
    if (args.output.len == 0) {
        args.output = try std.fs.path.join(strings, &.{ state, "latest" });
    }
    try args.firmware.validate(args.system_dir);
    const charset = try loadTextCharset(allocator, args);

    var config: script_module.Config = .{};
    var base: []const u8 = ".";
    if (args.script) |path| {
        const input = try std.fs.cwd().readFileAlloc(
            strings,
            path,
            1024 * 1024,
        );
        const parsed = try std.json.parseFromSlice(
            script_module.Config,
            strings,
            input,
            .{ .allocate = .alloc_always },
        );
        config = parsed.value;
        base = std.fs.path.dirname(path) orelse ".";
    }

    // Reject invalid scripts and paths before opening a window or booting.
    var script = try script_module.Script.init(
        allocator,
        strings,
        config,
        base,
    );
    defer script.deinit();

    const directories = [_][]const u8{
        args.system_dir,
        args.save_dir,
        args.output,
    };
    for (directories) |path| try std.fs.cwd().makePath(path);

    // Keep the bound path until VICE has stopped and the disk lock is
    // released. It prevents another launch during shutdown.
    var capture: CaptureServer = .{
        .allocator = allocator,
        .text_charset = charset,
        .commentary_enabled = .init(args.commentary),
        .firmware = args.firmware,
    };
    defer capture.deinit();

    var catalog = try Catalog.init(allocator, args.disks, args.storage_disks);
    defer catalog.deinit();
    var controller: Controller = .{ .catalog = &catalog };

    // The host owns the modem, independently of any resident/socket client.
    // Keep its transport alive through core shutdown and serial cleanup.
    var modem = try @import("modem.zig").Modem.start();
    defer modem.deinit();

    // Keep these objects at stable addresses: native callbacks refer to them.
    var clock = try std.time.Timer.start();
    var viewer = try Viewer.init(args.mute, args.borderless);
    defer viewer.deinit();
    if (args.commentary) try viewer.enableCommentary();

    var core = try Core.init(
        allocator,
        strings,
        args.core,
        args.system_dir,
        args.save_dir,
        &viewer,
        &clock,
    );
    defer core.deinit();
    try loadMechanicalSounds(&core, args);
    core.firmware = args.firmware;
    core.history.milliseconds = args.history_ms;
    // Startup can emit pixels before the core reports its frame rate.
    // Keep only one then; reserve the full ring before the paced loop.
    core.history.fps = 0;
    try core.start();
    if (catalog.hasCards()) {
        try core.attachSd2iec(args.core);
        controller.state.sd2iec_available = true;
    }
    core.attachModem(modem.fd) catch |err| {
        std.log.err("Cannot configure modem; rebuild the core with " ++
            "./scripts/build-core.sh", .{});
        return err;
    };
    if (!std.math.isFinite(core.av.timing.fps) or
        core.av.timing.fps < 1 or core.av.timing.fps > 1000)
        return error.InvalidFrameRate;
    core.history.fps = core.av.timing.fps;
    if (core.frame.pixels.len > 0) {
        var initial = try core.frame.clone(allocator);
        defer initial.deinit(allocator);
        core.frame = try core.history.append(
            allocator,
            initial.pixels.ptr,
            initial.width,
            initial.height,
            initial.pitch,
            initial.format,
            initial.captured_ns,
        );
    } else {
        const geometry = core.av.geometry;
        const bpp: usize = if (core.pixel_format == 1) 4 else 2;
        try core.history.prepare(
            allocator,
            geometry.base_width,
            geometry.base_height,
            geometry.base_width * bpp,
            core.pixel_format,
        );
    }
    capture.history = &core.history;
    try core.audio.configure(allocator, core.av.timing.sample_rate);
    try viewer.configureAudio(core.av.timing.sample_rate);
    core.powerOnSound();
    std.log.info("Timing: {d:.6} fps, {d:.0} Hz", .{
        core.av.timing.fps,
        core.av.timing.sample_rate,
    });

    // Bind only when requested. The worker owns socket I/O and encoding;
    // the live loop applies bounded commands and services capture copies.
    capture.controller = &controller;
    if (args.socket) |path| try capture.start(path);
    // Join before unwinding objects the worker can still access.
    defer capture.stopWorker();

    var writer: Observations = .{ .allocator = allocator };
    try writer.start();
    defer writer.deinit();

    var driver: Driver = .{
        .core = &core,
        .writer = &writer,
        .allocator = allocator,
        .output = args.output,
    };
    defer driver.actions.deinit(allocator);

    const previous_int = c.signal(c.SIGINT, onSignal);
    const previous_term = c.signal(c.SIGTERM, onSignal);
    defer {
        _ = c.signal(c.SIGINT, previous_int);
        _ = c.signal(c.SIGTERM, previous_term);
    }

    var intervals: TimingSamples = .{};
    var work: TimingSamples = .{};

    const start = clock.read();
    var deadline = start;
    var previous = start;
    var frames: u64 = 0;
    var late_frames: u64 = 0;

    // Script activity never determines whether emulation advances. It only
    // changes input state before the next normally paced core frame.
    while (!core.quit and !interrupted.load(.monotonic) and
        !capture.shutdownRequested())
    {
        const now = clock.read();
        const elapsed = now - start;
        if (args.seconds) |duration| {
            if (asSeconds(elapsed) >= duration) break;
        }
        if (viewer.poll()) break;
        if (frames != 0) intervals.append(now - previous);
        previous = now;

        try script.tick(elapsed, &driver);
        if (args.socket != null) {
            try controller.service(&script, &driver, clock.read());
            capture.epoch = controller.state.epoch;
        }
        if (core.quit) break;
        try core.run();
        if (!modem.failed and (!modem.running() or core.modemFailed())) {
            modem.failed = true;
            try core.attachModem(-1);
            modem.terminate();
            std.log.err("Modem failed; C64 continues offline. " ++
                "No restart or redial was attempted.", .{});
        }
        try viewer.configureAudio(core.av.timing.sample_rate);
        if (capture.commentary.take()) |text| {
            viewer.commentary.set(text, clock.read());
        }
        viewer.commentary_now = clock.read();
        if (core.frame.pixels.len > 0) {
            try viewer.present(core.frame, core.av.geometry.aspect_ratio);
            if (args.commentary and viewer.overlay == null) {
                capture.commentary_enabled.store(false, .release);
            }
        }

        if (args.socket != null) {
            capture.service(core.frame, &core.audio, clock.read());
        }

        const fps = core.av.timing.fps;
        if (!std.math.isFinite(fps) or fps < 1 or fps > 1000) {
            return error.InvalidFrameRate;
        }
        const period: u64 = @intFromFloat(std.time.ns_per_s / fps);
        frames += 1;
        work.append(clock.read() - now);
        deadline += period;

        // Normal frames sleep until their deadline. After a large stall,
        // reset the deadline instead of fast-forwarding through lost time.
        const after = clock.read();
        if (deadline > after) {
            std.Thread.sleep(deadline - after);
        } else if (after - deadline > period) {
            late_frames += 1;
            deadline = after;
        }
    }

    const elapsed = clock.read() - start;
    capture.stopWorker();
    if (core.frame.pixels.len != 0) try driver.observe("final.ppm");

    // Only shutdown waits for file output. The live loop never joins a job.
    core.stop();
    if (core.failed) |err| return err;
    writer.finish();
    if (writer.failed) return error.ObservationWriteFailed;

    std.mem.sort(u64, intervals.values(), {}, std.sort.asc(u64));
    std.mem.sort(u64, work.values(), {}, std.sort.asc(u64));
    const metrics = .{
        .elapsed_s = asSeconds(elapsed),
        .run_calls = frames,
        .effective_fps = @as(f64, @floatFromInt(frames)) / asSeconds(elapsed),
        .core_fps = core.av.timing.fps,
        .sample_rate = core.av.timing.sample_rate,
        .video_frames = core.video_frames,
        .duplicate_frames = core.duplicate_frames,
        .audio_frames = core.audio_frames,
        .audio_peak = viewer.peak,
        .audio_underrun_episodes = viewer.underruns,
        .audio_queue_resets = viewer.queue_resets,
        .audio_muted = args.mute,
        .mechanical_sound_events = .{
            .keyboard = core.keysound.serial,
            .joystick = core.joysound.serial,
            .power = core.powersound.serial,
        },
        .late_frames = late_frames,
        .timing_percentile_scope = "last_samples",
        .timing_sample_limit = TimingSamples.capacity,
        .frame_interval_ms = .{
            .samples = intervals.count,
            .median = percentile(intervals.values(), 0.5),
            .p95 = percentile(intervals.values(), 0.95),
            .max = millis(intervals.maximum),
        },
        .loop_work_ms = .{
            .samples = work.count,
            .p95 = percentile(work.values(), 0.95),
            .max = millis(work.maximum),
        },
        .observations_written = writer.completed,
        .last_frame_monotonic_ns = core.frame.captured_ns,
        .loop_start_monotonic_ns = start,
        .keyboard_callback = core.keyboard.callback != null,
        .disk_interface = core.disks.set_eject_state != null,
        .actions = driver.actions.items,
    };

    // Metrics are written after playback, so JSON and filesystem latency
    // cannot affect the frame timings being reported.
    const json = try std.json.Stringify.valueAlloc(
        allocator,
        metrics,
        .{ .whitespace = .indent_2 },
    );
    defer allocator.free(json);

    const path = try std.fs.path.join(
        allocator,
        &.{ args.output, "metrics.json" },
    );
    defer allocator.free(path);

    var file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(json);
    try file.writeAll("\n");

    std.log.info(
        "Finished: {d:.2} fps, {d} late frames, " ++
            "{d} audio underruns; {s}",
        .{
            metrics.effective_fps,
            late_frames,
            viewer.underruns,
            args.output,
        },
    );
}

test "commentary is an opt-in native startup switch" {
    const defaults = (try parseArguments(&.{@constCast("c64-host")})).?;
    try std.testing.expect(!defaults.commentary);

    const options = (try parseArguments(&.{
        @constCast("c64-host"),
        @constCast("--commentary"),
    })).?;
    try std.testing.expect(options.commentary);
}

test "borderless is an opt-in native startup switch" {
    const defaults = (try parseArguments(&.{@constCast("c64-host")})).?;
    try std.testing.expect(!defaults.borderless);

    const options = (try parseArguments(&.{
        @constCast("c64-host"),
        @constCast("--borderless"),
        @constCast("--mute"),
    })).?;
    try std.testing.expect(options.borderless);
    try std.testing.expect(options.mute);
}

test "explicit resource paths and sound toggles remain independent" {
    const options = (try parseArguments(&.{
        @constCast("c64-host"),
        @constCast("--core"),
        @constCast("/package/core.so"),
        @constCast("--sound-dir"),
        @constCast("/package/sounds"),
        @constCast("--keyboard-sound"),
        @constCast("/custom/keyboard.wav"),
        @constCast("--no-keyboard-sound"),
    })).?;
    try std.testing.expectEqualStrings("/package/core.so", options.core);
    try std.testing.expectEqualStrings("/package/sounds", options.sound_dir.?);
    try std.testing.expectEqualStrings(
        "/custom/keyboard.wav",
        options.keyboard_sound.?,
    );
    try std.testing.expect(!options.keyboard_enabled);
    try std.testing.expect(options.joystick_sound and options.power_sound);
}

test {
    _ = @import("frame.zig");
    _ = @import("script.zig");
    _ = @import("observations.zig");
    _ = @import("audio.zig");
    _ = @import("mechanical_sound.zig");
    _ = @import("png.zig");
    _ = @import("capture.zig");
    _ = @import("caption_overlay.zig");
    _ = @import("input.zig");
    _ = @import("live.zig");
    _ = @import("disks.zig");
}
