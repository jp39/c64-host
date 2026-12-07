const std = @import("std");
const c = @import("c.zig").c;
const dynamic = @import("dynamic.zig");
const commentary = @import("commentary.zig");
const endian = @import("builtin").cpu.arch.endian();

// Cairo's stable C ABI. Opaque handles avoid requiring development headers;
// only --commentary loads the optional system runtime and its system fonts.
const CString = [*:0]const u8;
const Surface = opaque {};
const Context = opaque {};
const Extents = extern struct {
    x_bearing: f64,
    y_bearing: f64,
    width: f64,
    height: f64,
    x_advance: f64,
    y_advance: f64,
};
const SurfaceCreate = *const fn (c_int, c_int, c_int) callconv(.c) *Surface;
const SelectFont = *const fn (
    *Context,
    CString,
    c_int,
    c_int,
) callconv(.c) void;
const MeasureText = *const fn (*Context, CString, *Extents) callconv(.c) void;
const SourceRgba = *const fn (*Context, f64, f64, f64, f64) callconv(.c) void;

const Api = struct {
    library: std.DynLib,
    cairo_image_surface_create: SurfaceCreate,
    cairo_surface_destroy: *const fn (*Surface) callconv(.c) void,
    cairo_surface_status: *const fn (*Surface) callconv(.c) c_int,
    cairo_surface_flush: *const fn (*Surface) callconv(.c) void,
    cairo_image_surface_get_data: *const fn (*Surface) callconv(.c) [*]u8,
    cairo_image_surface_get_stride: *const fn (*Surface) callconv(.c) c_int,
    cairo_create: *const fn (*Surface) callconv(.c) *Context,
    cairo_destroy: *const fn (*Context) callconv(.c) void,
    cairo_status: *const fn (*Context) callconv(.c) c_int,
    cairo_select_font_face: SelectFont,
    cairo_set_font_size: *const fn (*Context, f64) callconv(.c) void,
    cairo_text_extents: MeasureText,
    cairo_show_text: *const fn (*Context, [*:0]const u8) callconv(.c) void,
    cairo_move_to: *const fn (*Context, f64, f64) callconv(.c) void,
    cairo_set_source_rgba: SourceRgba,
    cairo_arc: *const fn (*Context, f64, f64, f64, f64, f64) callconv(.c) void,
    cairo_new_sub_path: *const fn (*Context) callconv(.c) void,
    cairo_close_path: *const fn (*Context) callconv(.c) void,
    cairo_fill_preserve: *const fn (*Context) callconv(.c) void,
    cairo_set_line_width: *const fn (*Context, f64) callconv(.c) void,
    cairo_stroke: *const fn (*Context) callconv(.c) void,
};

const Painter = struct {
    api: *const Api,
    context: *Context,

    pub fn width(self: Painter, text: []const u8) f64 {
        var buffer: [commentary.capacity + 1:0]u8 = @splat(0);
        @memcpy(buffer[0..text.len], text);
        var extents: Extents = undefined;
        self.api.cairo_text_extents(self.context, &buffer, &extents);
        return extents.x_advance;
    }

    fn rounded(self: Painter, width_px: f64, height_px: f64) void {
        const api = self.api;
        const ctx = self.context;
        const radius = 14;
        const pi: f64 = std.math.pi;
        api.cairo_new_sub_path(ctx);
        const left = 1 + radius;
        const right = width_px - 1 - radius;
        const top = 1 + radius;
        const bottom = height_px - 1 - radius;
        api.cairo_arc(ctx, right, top, radius, -pi / 2, 0);
        api.cairo_arc(ctx, right, bottom, radius, 0, pi / 2);
        api.cairo_arc(ctx, left, bottom, radius, pi / 2, pi);
        api.cairo_arc(ctx, left, top, radius, pi, 3 * pi / 2);
        api.cairo_close_path(ctx);
    }
};

pub const Overlay = struct {
    api: Api,
    texture: ?*c.SDL_Texture = null,
    width: c_int = 0,
    height: c_int = 0,

    pub fn init() !Overlay {
        return .{ .api = dynamic.open(Api, "libcairo.so.2") catch |err| {
            std.log.err("--commentary requires the Cairo runtime " ++
                "(libcairo.so.2) and a system sans-serif font", .{});
            return err;
        } };
    }

    pub fn deinit(self: *Overlay, sdl: anytype) void {
        if (self.texture) |texture| sdl.SDL_DestroyTexture(texture);
        self.api.library.close();
    }

    // Rebuild only on changed text or width. Fading changes texture alpha,
    // not font rasterization. No socket I/O or worker locks occur here.
    pub fn draw(
        self: *Overlay,
        sdl: anytype,
        renderer: ?*c.SDL_Renderer,
        caption: *commentary.Caption,
        now: u64,
        viewport: c.SDL_Rect,
    ) !void {
        const alpha = caption.alpha(now);
        if (alpha == 0 or viewport.w < 240 or viewport.h < 200) return;
        const width = @min(720, viewport.w - 40);
        if (caption.dirty or self.width != width) {
            try self.rasterize(sdl, renderer, caption.text, width);
            caption.dirty = false;
        }
        if (self.texture == null) return;
        const target: c.SDL_Rect = .{
            .x = viewport.x + @divTrunc(viewport.w - self.width, 2),
            .y = viewport.y + viewport.h - self.height - 20,
            .w = self.width,
            .h = self.height,
        };
        if (sdl.SDL_SetTextureAlphaMod(self.texture, alpha) != 0 or
            sdl.SDL_RenderCopy(renderer, self.texture, null, &target) != 0)
        {
            return error.CommentaryRenderFailed;
        }
    }

    fn rasterize(
        self: *Overlay,
        sdl: anytype,
        renderer: ?*c.SDL_Renderer,
        text: commentary.Text,
        width: c_int,
    ) !void {
        // 4 lines plus a small speaker label and padding, independent of
        // emulated resolution. Render at window pixels for smooth fonts.
        const height = 48 + commentary.max_lines * 27;
        const api = &self.api;
        const surface = api.cairo_image_surface_create(0, width, height);
        defer api.cairo_surface_destroy(surface);
        if (api.cairo_surface_status(surface) != 0) {
            return error.CommentaryRasterFailed;
        }
        const ctx = api.cairo_create(surface);
        defer api.cairo_destroy(ctx);
        const painter: Painter = .{ .api = api, .context = ctx };
        api.cairo_select_font_face(ctx, "sans-serif", 0, 0);
        api.cairo_set_font_size(ctx, 19);
        const lines = commentary.wrap(text, @floatFromInt(width - 40), painter);
        const card_height: c_int = @intCast(48 + lines.count * 27);

        painter.rounded(@floatFromInt(width), @floatFromInt(card_height));
        api.cairo_set_source_rgba(ctx, 0.045, 0.055, 0.085, 0.72);
        api.cairo_fill_preserve(ctx);
        api.cairo_set_line_width(ctx, 1);
        api.cairo_set_source_rgba(ctx, 0.8, 0.84, 0.96, 0.28);
        api.cairo_stroke(ctx);

        api.cairo_set_font_size(ctx, 11);
        api.cairo_set_source_rgba(ctx, 0.69, 0.75, 0.96, 1);
        api.cairo_move_to(ctx, 20, 26);
        api.cairo_show_text(ctx, "RESIDENT");
        api.cairo_set_font_size(ctx, 19);
        api.cairo_set_source_rgba(ctx, 0.96, 0.97, 1, 1);
        for (0..lines.count) |row| {
            api.cairo_move_to(ctx, 20, @floatFromInt(54 + row * 27));
            api.cairo_show_text(ctx, lines.get(row));
        }
        if (api.cairo_status(ctx) != 0) return error.CommentaryRasterFailed;
        api.cairo_surface_flush(surface);
        const pixels = api.cairo_image_surface_get_data(surface);
        const stride = api.cairo_image_surface_get_stride(surface);

        // Cairo stores premultiplied native-endian ARGB32. SDL's standard
        // blend mode needs straight alpha; convert the owned surface once.
        for (0..@intCast(card_height)) |y| {
            const row = pixels + y * @as(usize, @intCast(stride));
            for (0..@intCast(width)) |x| {
                const pixel = row[x * 4 ..][0..4];
                const argb = std.mem.readInt(u32, pixel, endian);
                const a = argb >> 24;
                if (a == 0) continue;
                const r: u32 = @min(255, ((argb >> 16) & 255) * 255 / a);
                const g: u32 = @min(255, ((argb >> 8) & 255) * 255 / a);
                const b: u32 = @min(255, (argb & 255) * 255 / a);
                const straight = (a << 24) | (r << 16) | (g << 8) | b;
                std.mem.writeInt(u32, pixel, straight, endian);
            }
        }

        const texture = sdl.SDL_CreateTexture(
            renderer,
            c.SDL_PIXELFORMAT_ARGB8888,
            c.SDL_TEXTUREACCESS_STATIC,
            width,
            card_height,
        ) orelse return error.CommentaryTextureFailed;
        errdefer sdl.SDL_DestroyTexture(texture);
        if (sdl.SDL_SetTextureBlendMode(texture, c.SDL_BLENDMODE_BLEND) != 0 or
            sdl.SDL_UpdateTexture(texture, null, pixels, stride) != 0)
        {
            return error.CommentaryTextureFailed;
        }
        if (self.texture) |old| sdl.SDL_DestroyTexture(old);
        self.texture = texture;
        self.width = width;
        self.height = card_height;
    }
};
