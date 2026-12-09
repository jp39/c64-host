const std = @import("std");
const dynamic = @import("dynamic.zig");
const commentary = @import("commentary.zig");

pub const Handle = opaque {};
const Iter = opaque {};
const Font = opaque {};
const Rect = extern struct { x: c_int, y: c_int, w: c_int, h: c_int };
const unit = 1024;

// Pango/PangoCairo's stable C ABI. It owns shaping, styled word wrapping,
// glyph fallback, and font measurement; Cairo still owns our pixel surface.
pub const Api = struct {
    library: std.DynLib,
    pango_cairo_create_layout: *const fn (*anyopaque) callconv(.c) *Handle,
    pango_cairo_show_layout: *const fn (
        *anyopaque,
        *Handle,
    ) callconv(.c) void,
    pango_layout_set_markup: *const fn (
        *Handle,
        [*:0]const u8,
        c_int,
    ) callconv(.c) void,
    pango_layout_get_text: *const fn (
        *Handle,
    ) callconv(.c) [*:0]const u8,
    pango_layout_set_text: *const fn (
        *Handle,
        [*:0]const u8,
        c_int,
    ) callconv(.c) void,
    pango_layout_set_width: *const fn (*Handle, c_int) callconv(.c) void,
    pango_layout_set_wrap: *const fn (*Handle, c_int) callconv(.c) void,
    pango_layout_set_ellipsize: *const fn (*Handle, c_int) callconv(.c) void,
    pango_layout_set_spacing: *const fn (*Handle, c_int) callconv(.c) void,
    pango_layout_set_font_description: *const fn (
        *Handle,
        *Font,
    ) callconv(.c) void,
    pango_font_description_from_string: *const fn (
        [*:0]const u8,
    ) callconv(.c) *Font,
    pango_font_description_set_absolute_size: *const fn (
        *Font,
        f64,
    ) callconv(.c) void,
    pango_font_description_free: *const fn (*Font) callconv(.c) void,
    pango_layout_get_iter: *const fn (*Handle) callconv(.c) *Iter,
    pango_layout_iter_get_line_extents: *const fn (
        *Iter,
        ?*Rect,
        *Rect,
    ) callconv(.c) void,
    pango_layout_iter_next_line: *const fn (*Iter) callconv(.c) c_int,
    pango_layout_iter_free: *const fn (*Iter) callconv(.c) void,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,

    pub fn init() !Api {
        return dynamic.open(Api, "libpangocairo-1.0.so.0");
    }

    pub fn create(self: *const Api, ctx: *anyopaque, width: c_int) *Handle {
        const layout = self.pango_cairo_create_layout(ctx);
        self.pango_layout_set_width(layout, width * unit);
        self.pango_layout_set_wrap(layout, 2); // Word boundaries, then chars.
        self.pango_layout_set_spacing(layout, 4 * unit);
        self.font(layout, 17);
        return layout;
    }

    pub fn font(self: *const Api, layout: *Handle, size: f64) void {
        const desc = self.pango_font_description_from_string("monospace");
        defer self.pango_font_description_free(desc);
        self.pango_font_description_set_absolute_size(desc, size * unit);
        self.pango_layout_set_font_description(layout, desc);
    }

    pub fn paginate(self: *const Api, layout: *Handle) Pages {
        var result: Pages = .{};
        const iter = self.pango_layout_get_iter(layout);
        defer self.pango_layout_iter_free(iter);
        var lines: usize = 0;
        while (true) {
            var rect: Rect = undefined;
            self.pango_layout_iter_get_line_extents(iter, null, &rect);
            const top = @divFloor(rect.y, unit);
            const bottom = @divFloor(rect.y + rect.h + unit - 1, unit);
            const first = result.items[result.count - 1].top;
            if (lines > 0 and (lines == 4 or bottom - first > 132)) {
                result.count += 1;
                lines = 0;
            }
            const page = &result.items[result.count - 1];
            if (lines == 0) page.top = top;
            page.bottom = bottom;
            lines += 1;
            if (self.pango_layout_iter_next_line(iter) == 0) break;
        }
        return result;
    }
};

pub const Page = struct { top: c_int = 0, bottom: c_int = 0 };
pub const Pages = struct {
    // An input byte cannot create more than one visible line, except for
    // bounded block separators emitted by our Markdown adapter.
    items: [commentary.capacity * 2 + 1]Page = @splat(.{}),
    count: usize = 1,
};
