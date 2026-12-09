const std = @import("std");
const c = @import("c.zig").c;
const dynamic = @import("dynamic.zig");
const commentary = @import("commentary.zig");
const Markdown = @import("markdown.zig");
const Layout = @import("caption_layout.zig");
const endian = @import("builtin").cpu.arch.endian();

// Cairo's stable C ABI. Opaque handles avoid requiring development headers;
// only --commentary loads the optional system runtime and its system fonts.
const Surface = opaque {};
const Context = opaque {};
const SurfaceCreate = *const fn (c_int, c_int, c_int) callconv(.c) *Surface;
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
    cairo_move_to: *const fn (*Context, f64, f64) callconv(.c) void,
    cairo_set_source_rgba: SourceRgba,
    cairo_arc: *const fn (*Context, f64, f64, f64, f64, f64) callconv(.c) void,
    cairo_rectangle: *const fn (
        *Context,
        f64,
        f64,
        f64,
        f64,
    ) callconv(.c) void,
    cairo_clip: *const fn (*Context) callconv(.c) void,
    cairo_save: *const fn (*Context) callconv(.c) void,
    cairo_restore: *const fn (*Context) callconv(.c) void,
    cairo_new_sub_path: *const fn (*Context) callconv(.c) void,
    cairo_close_path: *const fn (*Context) callconv(.c) void,
    cairo_fill_preserve: *const fn (*Context) callconv(.c) void,
    cairo_set_line_width: *const fn (*Context, f64) callconv(.c) void,
    cairo_stroke: *const fn (*Context) callconv(.c) void,
};

const Painter = struct {
    api: *const Api,
    context: *Context,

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
    markdown: Markdown.Api,
    layout: Layout.Api,
    page: usize = 0,
    texture: ?*c.SDL_Texture = null,
    width: c_int = 0,
    height: c_int = 0,

    pub fn init() !Overlay {
        var api = try dynamic.open(Api, "libcairo.so.2");
        errdefer api.library.close();
        var markdown = try Markdown.Api.init();
        errdefer markdown.library.close();
        const layout = try Layout.Api.init();
        return .{ .api = api, .markdown = markdown, .layout = layout };
    }

    pub fn deinit(self: *Overlay, sdl: anytype) void {
        if (self.texture) |texture| sdl.SDL_DestroyTexture(texture);
        self.layout.library.close();
        self.markdown.library.close();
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
        if (caption.text.len == 0 or
            viewport.w < 240 or viewport.h < 200) return;
        const width = @min(720, viewport.w - 40);
        if (caption.dirty or self.width != width or
            self.page != caption.page(now))
        {
            try self.rasterize(sdl, renderer, caption, now, width);
            caption.dirty = false;
        }
        const alpha = caption.alpha(now);
        if (alpha == 0 or self.texture == null) return;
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
        caption: *commentary.Caption,
        now: u64,
        width: c_int,
    ) !void {
        // Four measured lines, plus the model label and padding. Rasterize
        // only the current page; Pango lays out the complete bounded reply.
        const height = 180;
        const api = &self.api;
        const surface = api.cairo_image_surface_create(0, width, height);
        defer api.cairo_surface_destroy(surface);
        if (api.cairo_surface_status(surface) != 0) {
            return error.CommentaryRasterFailed;
        }
        const ctx = api.cairo_create(surface);
        defer api.cairo_destroy(ctx);
        const painter: Painter = .{ .api = api, .context = ctx };
        const markup = try self.markdown.render(caption.text.slice());
        const layout = self.layout.create(ctx, width - 40);
        defer self.layout.g_object_unref(layout);
        self.layout.pango_layout_set_markup(layout, markup.slice(), -1);
        const pages = self.layout.paginate(layout);
        caption.pages = pages.count;
        self.page = caption.page(now);
        const page = pages.items[self.page];
        const body_height = @min(height - 48, page.bottom - page.top);
        const card_height: c_int = 48 + body_height;

        painter.rounded(@floatFromInt(width), @floatFromInt(card_height));
        api.cairo_set_source_rgba(ctx, 0.045, 0.055, 0.085, 0.72);
        api.cairo_fill_preserve(ctx);
        api.cairo_set_line_width(ctx, 1);
        api.cairo_set_source_rgba(ctx, 0.8, 0.84, 0.96, 0.28);
        api.cairo_stroke(ctx);

        const label = self.layout.create(ctx, width - 40);
        defer self.layout.g_object_unref(label);
        self.layout.font(label, 11);
        self.layout.pango_layout_set_ellipsize(label, 3);
        const model = std.mem.sliceTo(&caption.text.model, 0);
        self.layout.pango_layout_set_text(label, if (model.len == 0)
            "MODEL"
        else
            model, -1);
        api.cairo_set_source_rgba(ctx, 0.69, 0.75, 0.96, 1);
        api.cairo_move_to(ctx, 20, 12);
        self.layout.pango_cairo_show_layout(ctx, label);

        api.cairo_save(ctx);
        api.cairo_rectangle(
            ctx,
            20,
            36,
            @floatFromInt(width - 40),
            @floatFromInt(body_height),
        );
        api.cairo_clip(ctx);
        api.cairo_set_source_rgba(ctx, 0.96, 0.97, 1, 1);
        api.cairo_move_to(ctx, 20, @floatFromInt(36 - page.top));
        self.layout.pango_cairo_show_layout(ctx, layout);
        api.cairo_restore(ctx);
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

test "Pango styles and pagination preserve the beginning and all lines" {
    var overlay = Overlay.init() catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer overlay.layout.library.close();
    defer overlay.markdown.library.close();
    defer overlay.api.library.close();

    const surface = overlay.api.cairo_image_surface_create(0, 240, 180);
    defer overlay.api.cairo_surface_destroy(surface);
    const ctx = overlay.api.cairo_create(surface);
    defer overlay.api.cairo_destroy(ctx);
    const layout = overlay.layout.create(ctx, 200);
    defer overlay.layout.g_object_unref(layout);
    const markup = try overlay.markdown.render(
        "**first**\n\nsecond\n\nthird\n\nfourth\n\nfifth",
    );
    overlay.layout.pango_layout_set_markup(layout, markup.slice(), -1);

    try std.testing.expectEqualStrings(
        "first\nsecond\nthird\nfourth\nfifth",
        std.mem.span(overlay.layout.pango_layout_get_text(layout)),
    );
    const pages = overlay.layout.paginate(layout);
    try std.testing.expectEqual(@as(usize, 2), pages.count);
    try std.testing.expectEqual(@as(c_int, 0), pages.items[0].top);
    try std.testing.expect(pages.items[0].bottom <= pages.items[1].top);

    // Exercise drawing as well as layout; no SDL window or core is needed.
    overlay.api.cairo_move_to(ctx, 0, 0);
    overlay.layout.pango_cairo_show_layout(ctx, layout);
    try std.testing.expectEqual(@as(c_int, 0), overlay.api.cairo_status(ctx));
}
