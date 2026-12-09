const std = @import("std");
const c = @import("c.zig").c;
const dynamic = @import("dynamic.zig");
const Frame = @import("frame.zig").Frame;
const Overlay = @import("caption_overlay.zig").Overlay;

// Import signatures from SDL headers, then resolve the installed runtime.
// This avoids requiring a system-wide SDL development package or linker shim.
pub const Api = struct {
    library: std.DynLib,
    SDL_Init: @TypeOf(&c.SDL_Init),
    SDL_Quit: @TypeOf(&c.SDL_Quit),
    SDL_GetError: @TypeOf(&c.SDL_GetError),
    SDL_CreateWindow: @TypeOf(&c.SDL_CreateWindow),
    SDL_DestroyWindow: @TypeOf(&c.SDL_DestroyWindow),
    SDL_SetWindowSize: @TypeOf(&c.SDL_SetWindowSize),
    SDL_CreateRenderer: @TypeOf(&c.SDL_CreateRenderer),
    SDL_DestroyRenderer: @TypeOf(&c.SDL_DestroyRenderer),
    SDL_CreateTexture: @TypeOf(&c.SDL_CreateTexture),
    SDL_DestroyTexture: @TypeOf(&c.SDL_DestroyTexture),
    SDL_UpdateTexture: @TypeOf(&c.SDL_UpdateTexture),
    SDL_RenderSetLogicalSize: @TypeOf(&c.SDL_RenderSetLogicalSize),
    SDL_SetRenderDrawColor: @TypeOf(&c.SDL_SetRenderDrawColor),
    SDL_RenderClear: @TypeOf(&c.SDL_RenderClear),
    SDL_RenderCopy: @TypeOf(&c.SDL_RenderCopy),
    SDL_RenderPresent: @TypeOf(&c.SDL_RenderPresent),
    SDL_GetRendererOutputSize: @TypeOf(&c.SDL_GetRendererOutputSize),
    SDL_SetTextureBlendMode: @TypeOf(&c.SDL_SetTextureBlendMode),
    SDL_SetTextureAlphaMod: @TypeOf(&c.SDL_SetTextureAlphaMod),
    SDL_PollEvent: @TypeOf(&c.SDL_PollEvent),
    SDL_OpenAudioDevice: @TypeOf(&c.SDL_OpenAudioDevice),
    SDL_CloseAudioDevice: @TypeOf(&c.SDL_CloseAudioDevice),
    SDL_PauseAudioDevice: @TypeOf(&c.SDL_PauseAudioDevice),
    SDL_QueueAudio: @TypeOf(&c.SDL_QueueAudio),
    SDL_GetQueuedAudioSize: @TypeOf(&c.SDL_GetQueuedAudioSize),
    SDL_ClearQueuedAudio: @TypeOf(&c.SDL_ClearQueuedAudio),
};

pub const Viewer = struct {
    api: Api,
    window: ?*c.SDL_Window = null,
    renderer: ?*c.SDL_Renderer = null,
    texture: ?*c.SDL_Texture = null,
    texture_width: usize = 0,
    texture_height: usize = 0,
    texture_format: c_uint = 99,
    audio_device: c.SDL_AudioDeviceID = 0,
    audio_rate: c_int = 0,
    audio_started: bool = false,
    was_empty: bool = false,
    underruns: u64 = 0,
    queue_resets: u64 = 0,
    peak: u16 = 0,
    muted: bool,
    overlay: ?Overlay = null,
    commentary: @import("commentary.zig").Caption = .{},
    commentary_now: u64 = 0,
    video_width: c_int = 0,
    video_height: c_int = 0,

    pub fn init(muted: bool, borderless: bool) !Viewer {
        var self: Viewer = .{
            .api = try dynamic.open(Api, "libSDL2-2.0.so.0"),
            .muted = muted,
        };
        errdefer self.deinit();

        const audio_flag: u32 = if (muted) 0 else c.SDL_INIT_AUDIO;
        if (self.api.SDL_Init(c.SDL_INIT_VIDEO | audio_flag) != 0) {
            return self.failure();
        }
        // Only desktop decorations change; keep the resizable content area.
        const border_flag: u32 = if (borderless) c.SDL_WINDOW_BORDERLESS else 0;
        self.window = self.api.SDL_CreateWindow(
            "C64 Zig host",
            c.SDL_WINDOWPOS_CENTERED,
            c.SDL_WINDOWPOS_CENTERED,
            768,
            544,
            @as(u32, c.SDL_WINDOW_RESIZABLE) | border_flag,
        ) orelse return self.failure();

        // Do not request vsync: the emulated machine owns the frame cadence.
        // Software rendering also lets the dummy video driver run in tests.
        self.renderer = self.api.SDL_CreateRenderer(
            self.window,
            -1,
            c.SDL_RENDERER_ACCELERATED,
        );
        if (self.renderer == null) {
            self.renderer = self.api.SDL_CreateRenderer(
                self.window,
                -1,
                c.SDL_RENDERER_SOFTWARE,
            );
        }
        if (self.renderer == null) return self.failure();

        return self;
    }

    fn failure(self: *Viewer) error{SdlFailure} {
        std.log.err("SDL: {s}", .{self.api.SDL_GetError()});
        return error.SdlFailure;
    }

    pub fn configureAudio(self: *Viewer, rate: f64) !void {
        if (!std.math.isFinite(rate) or rate < 8000 or rate > 192000) {
            return error.InvalidAudioRate;
        }
        const hz: c_int = @intFromFloat(@round(rate));
        if (self.muted or hz == self.audio_rate) return;

        if (self.audio_device != 0) {
            self.api.SDL_CloseAudioDevice(self.audio_device);
        }

        // Libretro supplies native-endian, signed 16-bit stereo samples.
        // Refuse format changes instead of silently misinterpreting samples.
        var wanted = std.mem.zeroes(c.SDL_AudioSpec);
        wanted.freq = hz;
        wanted.format = c.AUDIO_S16SYS;
        wanted.channels = 2;
        wanted.samples = 1024;
        var obtained: c.SDL_AudioSpec = undefined;
        self.audio_device = self.api.SDL_OpenAudioDevice(
            null,
            0,
            &wanted,
            &obtained,
            0,
        );
        if (self.audio_device == 0) return self.failure();

        self.audio_rate = hz;
        self.audio_started = false;
        self.was_empty = false;
    }

    pub fn audio(
        self: *Viewer,
        samples: [*c]const i16,
        frames: usize,
    ) !void {
        if (frames > 65536) return error.InvalidAudioBatch;
        for (samples[0 .. frames * 2]) |value| {
            self.peak = @max(self.peak, @abs(value));
        }
        if (self.muted or self.audio_device == 0 or frames == 0) return;

        // SDL copies the batch, so the core may reuse its buffer on return.
        const byte_count: u32 = @intCast(frames * 4);
        const result = self.api.SDL_QueueAudio(
            self.audio_device,
            samples,
            byte_count,
        );
        if (result != 0) return self.failure();

        const queued = self.api.SDL_GetQueuedAudioSize(self.audio_device);
        const bytes_per_second = @as(u32, @intCast(self.audio_rate)) * 4;
        const startup_bytes = bytes_per_second * 80 / 1000;
        if (!self.audio_started and queued >= startup_bytes) {
            self.api.SDL_PauseAudioDevice(self.audio_device, 0);
            self.audio_started = true;
        }

        // A clock mismatch must not turn into unbounded playback latency.
        // Count and re-prime queues above 500 ms; resampling is future work.
        if (queued > bytes_per_second / 2) {
            self.queue_resets += 1;
            self.api.SDL_ClearQueuedAudio(self.audio_device);
            self.api.SDL_PauseAudioDevice(self.audio_device, 1);
            self.audio_started = false;
        }
    }

    /// Only graceful shutdown waits briefly for its physical switch tail.
    /// No core runs, socket I/O, or worker lock is involved in this drain.
    pub fn drainAudio(self: *Viewer) !void {
        if (self.muted or self.audio_device == 0) return;
        var timer = try std.time.Timer.start();
        while (self.api.SDL_GetQueuedAudioSize(self.audio_device) > 0) {
            if (timer.read() >= 250 * std.time.ns_per_ms) {
                return error.AudioDrainTimeout;
            }
            std.Thread.sleep(2 * std.time.ns_per_ms);
        }
    }

    pub fn clearVideo(self: *Viewer) !void {
        _ = self.api.SDL_SetRenderDrawColor(self.renderer, 0, 0, 0, 255);
        if (self.api.SDL_RenderClear(self.renderer) != 0) {
            return self.failure();
        }
        self.api.SDL_RenderPresent(self.renderer);
    }

    pub fn clearAudio(self: *Viewer) void {
        if (self.audio_device != 0) {
            self.api.SDL_PauseAudioDevice(self.audio_device, 1);
            self.api.SDL_ClearQueuedAudio(self.audio_device);
        }
        self.audio_started = false;
        self.was_empty = false;
    }

    /// Process window lifecycle only; human keys and gamepads are ignored.
    pub fn poll(self: *Viewer) bool {
        var event: c.SDL_Event = undefined;
        var quit = false;
        while (self.api.SDL_PollEvent(&event) != 0) {
            const close_window = event.type == c.SDL_WINDOWEVENT and
                event.window.event == c.SDL_WINDOWEVENT_CLOSE;
            if (event.type == c.SDL_QUIT or close_window) quit = true;
        }

        // Count transitions into an empty queue, not every empty frame.
        if (self.audio_device != 0 and self.audio_started) {
            const queued = self.api.SDL_GetQueuedAudioSize(self.audio_device);
            const empty = queued == 0;
            if (empty and !self.was_empty) self.underruns += 1;
            self.was_empty = empty;
        }

        return quit;
    }

    pub fn present(self: *Viewer, frame: Frame, aspect: f32) !void {
        const changed = self.texture_width != frame.width or
            self.texture_height != frame.height or
            self.texture_format != frame.format;
        if (changed) try self.configureTexture(frame, aspect);

        const result = self.api.SDL_UpdateTexture(
            self.texture,
            null,
            frame.pixels.ptr,
            @intCast(frame.pitch),
        );
        if (result != 0) return self.failure();

        _ = self.api.SDL_SetRenderDrawColor(self.renderer, 0, 0, 0, 255);
        if (self.api.SDL_RenderClear(self.renderer) != 0) {
            return self.failure();
        }
        if (self.api.SDL_RenderCopy(
            self.renderer,
            self.texture,
            null,
            null,
        ) != 0) return self.failure();
        if (self.overlay != null) try self.drawCommentary();
        self.api.SDL_RenderPresent(self.renderer);
    }

    fn configureTexture(self: *Viewer, frame: Frame, aspect: f32) !void {
        if (self.texture) |texture| self.api.SDL_DestroyTexture(texture);

        const formats = [_]u32{
            c.SDL_PIXELFORMAT_RGB555,
            c.SDL_PIXELFORMAT_XRGB8888,
            c.SDL_PIXELFORMAT_RGB565,
        };
        self.texture = self.api.SDL_CreateTexture(
            self.renderer,
            formats[frame.format],
            c.SDL_TEXTUREACCESS_STREAMING,
            @intCast(frame.width),
            @intCast(frame.height),
        );
        if (self.texture == null) return self.failure();

        // Honor pixel aspect ratio while SDL letterboxes resized windows.
        const height: f32 = @floatFromInt(frame.height);
        const valid_aspect = std.math.isFinite(aspect) and aspect > 0;
        const ratio = if (valid_aspect)
            aspect
        else
            @as(f32, @floatFromInt(frame.width)) / height;
        const width: c_int = @intFromFloat(@round(height * ratio));
        self.video_width = width;
        self.video_height = @intCast(frame.height);
        const result = self.api.SDL_RenderSetLogicalSize(
            self.renderer,
            width,
            @intCast(frame.height),
        );
        if (result != 0) return self.failure();

        if (self.texture_width == 0) {
            self.api.SDL_SetWindowSize(
                self.window,
                width * 2,
                @intCast(frame.height * 2),
            );
        }
        self.texture_width = frame.width;
        self.texture_height = frame.height;
        self.texture_format = frame.format;
    }

    pub fn enableCommentary(self: *Viewer) !void {
        self.overlay = Overlay.init() catch |err| {
            std.log.err("--commentary requires Cairo, PangoCairo, " ++
                "MD4C runtimes and an installed monospace font", .{});
            return err;
        };
    }

    fn drawCommentary(self: *Viewer) !void {
        var width: c_int = 0;
        var height: c_int = 0;
        if (self.api.SDL_GetRendererOutputSize(
            self.renderer,
            &width,
            &height,
        ) != 0) return self.failure();

        // Match the letterboxed C64 picture, then draw at physical window
        // resolution. Restoring logical size preserves the next core frame.
        const scale = @min(
            @as(f64, @floatFromInt(width)) /
                @as(f64, @floatFromInt(self.video_width)),
            @as(f64, @floatFromInt(height)) /
                @as(f64, @floatFromInt(self.video_height)),
        );
        const w: c_int = @intFromFloat(@round(
            @as(f64, @floatFromInt(self.video_width)) * scale,
        ));
        const h: c_int = @intFromFloat(@round(
            @as(f64, @floatFromInt(self.video_height)) * scale,
        ));
        if (self.api.SDL_RenderSetLogicalSize(self.renderer, 0, 0) != 0) {
            return self.failure();
        }
        defer _ = self.api.SDL_RenderSetLogicalSize(
            self.renderer,
            self.video_width,
            self.video_height,
        );
        self.overlay.?.draw(
            &self.api,
            self.renderer,
            &self.commentary,
            self.commentary_now,
            .{
                .x = @divTrunc(width - w, 2),
                .y = @divTrunc(height - h, 2),
                .w = w,
                .h = h,
            },
        ) catch |err| {
            // Cosmetic failure must not stop the machine or its input expiry.
            std.log.warn("Commentary disabled: {s}", .{@errorName(err)});
            self.overlay.?.deinit(&self.api);
            self.overlay = null;
        };
    }

    pub fn deinit(self: *Viewer) void {
        if (self.overlay) |*overlay| overlay.deinit(&self.api);
        // Destroy dependents before unloading SDL and its function pointers.
        if (self.audio_device != 0) {
            self.api.SDL_CloseAudioDevice(self.audio_device);
        }
        if (self.texture) |texture| self.api.SDL_DestroyTexture(texture);
        if (self.renderer) |renderer| self.api.SDL_DestroyRenderer(renderer);
        if (self.window) |window| self.api.SDL_DestroyWindow(window);
        self.api.SDL_Quit();
        self.api.library.close();
    }
};
