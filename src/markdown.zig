const std = @import("std");
const dynamic = @import("dynamic.zig");
const commentary = @import("commentary.zig");

// MD4C's public UTF-8 ABI (md4c.h, release 0.5.2). Loading is optional,
// just like Cairo: normal emulation never loads the Markdown runtime.
const Event = *const fn (c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int;
const Parser = extern struct {
    abi_version: c_uint = 0,
    flags: c_uint = 0x0060 | 0x0200, // No raw HTML; enable strikethrough.
    enter_block: Event = enterBlock,
    leave_block: Event = leaveBlock,
    enter_span: Event = enterSpan,
    leave_span: Event = leaveSpan,
    text: *const fn (
        c_int,
        [*]const u8,
        c_uint,
        ?*anyopaque,
    ) callconv(.c) c_int = text,
    debug_log: ?*const fn ([*:0]const u8, ?*anyopaque) callconv(.c) void = null,
    syntax: ?*const fn () callconv(.c) void = null,
};

pub const Api = struct {
    library: std.DynLib,
    md_parse: *const fn (
        [*]const u8,
        c_uint,
        *const Parser,
        ?*anyopaque,
    ) callconv(.c) c_int,

    pub fn init() !Api {
        return dynamic.open(Api, "libmd4c.so.0");
    }

    pub fn render(self: *const Api, value: []const u8) !Markup {
        var result: Markup = .{};
        if (self.md_parse(value.ptr, @intCast(value.len), &.{}, &result) != 0) {
            return error.MarkdownRenderFailed;
        }
        // Block separation must not create trailing empty caption pages.
        while (result.len > 0 and result.bytes[result.len - 1] == '\n') {
            result.len -= 1;
        }
        result.bytes[result.len] = 0;
        return result;
    }
};

pub const Markup = struct {
    bytes: [commentary.capacity * 16:0]u8 = @splat(0),
    len: usize = 0,
    lists: [commentary.capacity / 2]List = @splat(.{}),
    depth: usize = 0,

    const List = struct { ordered: bool = false, next: u32 = 0 };

    fn append(self: *Markup, value: []const u8) c_int {
        if (self.len + value.len > self.bytes.len) return 1;
        @memcpy(self.bytes[self.len..][0..value.len], value);
        self.len += value.len;
        return 0;
    }

    fn escaped(self: *Markup, value: []const u8) c_int {
        for (value) |ch| {
            const rc = switch (ch) {
                '&' => self.append("&amp;"),
                '<' => self.append("&lt;"),
                '>' => self.append("&gt;"),
                else => self.append(&.{ch}),
            };
            if (rc != 0) return rc;
        }
        return 0;
    }

    pub fn slice(self: *const Markup) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }
};

fn state(data: ?*anyopaque) *Markup {
    return @ptrCast(@alignCast(data.?));
}

fn enterBlock(
    kind: c_int,
    detail: ?*anyopaque,
    data: ?*anyopaque,
) callconv(.c) c_int {
    const out = state(data);
    if (kind == 2 or kind == 3) {
        if (out.depth == out.lists.len) return 1;
        // MD_BLOCK_OL_DETAIL starts with an unsigned start number.
        const start: *const c_uint = @ptrCast(@alignCast(detail.?));
        out.lists[out.depth] = .{
            .ordered = kind == 3,
            .next = if (kind == 3) start.* else 0,
        };
        out.depth += 1;
    }
    if (kind == 4 and out.depth > 0) {
        const list = &out.lists[out.depth - 1];
        for (0..@min(out.depth - 1, 8)) |_| {
            if (out.append("  ") != 0) return 1;
        }
        if (list.ordered) {
            var buffer: [24]u8 = undefined;
            const label = std.fmt.bufPrint(
                &buffer,
                "{d}. ",
                .{list.next},
            ) catch return 1;
            list.next +|= 1;
            return out.append(label);
        }
    }
    return switch (kind) {
        1 => out.append("│ "), // Quote; never interpret HTML or fetch URLs.
        4 => out.append("• "),
        5 => out.append("────────\n"),
        6 => out.append("<b>"),
        7 => out.append("<tt>"),
        else => 0,
    };
}

fn leaveBlock(
    kind: c_int,
    _: ?*anyopaque,
    data: ?*anyopaque,
) callconv(.c) c_int {
    const out = state(data);
    if ((kind == 2 or kind == 3) and out.depth > 0) out.depth -= 1;
    const close = switch (kind) {
        6 => "</b>",
        7 => "</tt>",
        else => "",
    };
    if (out.append(close) != 0) return 1;
    return switch (kind) {
        1, 2, 3, 4, 6, 7, 9 => out.append("\n"),
        else => 0,
    };
}

fn span(kind: c_int, opening: bool) []const u8 {
    return switch (kind) {
        0 => if (opening) "<i>" else "</i>",
        1 => if (opening) "<b>" else "</b>",
        4 => if (opening) "<tt>" else "</tt>",
        5 => if (opening) "<s>" else "</s>",
        else => "", // Links/images keep their label, never their resource.
    };
}

fn enterSpan(
    kind: c_int,
    _: ?*anyopaque,
    data: ?*anyopaque,
) callconv(.c) c_int {
    return state(data).append(span(kind, true));
}

fn leaveSpan(
    kind: c_int,
    _: ?*anyopaque,
    data: ?*anyopaque,
) callconv(.c) c_int {
    return state(data).append(span(kind, false));
}

fn text(
    kind: c_int,
    value: [*]const u8,
    size: c_uint,
    data: ?*anyopaque,
) callconv(.c) c_int {
    const out = state(data);
    if (kind == 2) return out.append("\n");
    if (kind == 3) return out.append(" ");
    const content = value[0..size];
    // Pango understands XML entities and numeric references. Other HTML
    // entities stay literal rather than injecting unsupported markup.
    if (kind == 4 and content.len >= 3) {
        if (content[1] == '#') {
            // Decode ourselves so invalid XML scalars cannot invalidate an
            // otherwise safe Pango document. Escaping still applies.
            const hex = content.len > 3 and
                (content[2] == 'x' or content[2] == 'X');
            const digits = content[if (hex) 3 else 2 .. content.len - 1];
            var scalar = std.fmt.parseInt(
                u21,
                digits,
                if (hex) 16 else 10,
            ) catch 0xfffd;
            const control = scalar < 32 or
                (scalar >= 127 and scalar <= 159);
            if (control and scalar != '\n') scalar = 0xfffd;
            var encoded: [4]u8 = undefined;
            const count = std.unicode.utf8Encode(scalar, &encoded) catch {
                return out.append("�");
            };
            return out.escaped(encoded[0..count]);
        }
        const xml =
            std.mem.eql(u8, content, "&amp;") or
            std.mem.eql(u8, content, "&lt;") or
            std.mem.eql(u8, content, "&gt;") or
            std.mem.eql(u8, content, "&quot;") or
            std.mem.eql(u8, content, "&apos;");
        if (xml) return out.append(content);
    }
    return out.escaped(content);
}

test "Markdown parser emits bounded safe Pango styles" {
    var api = Api.init() catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer api.library.close();

    const rendered = try api.render(
        "**bold** and *italic* with `code` & <tag>\n\n" ++
            "[label](https://example.com) ![alt](file:///private)",
    );
    try std.testing.expectEqualStrings(
        "<b>bold</b> and <i>italic</i> with <tt>code</tt> &amp; " ++
            "&lt;tag&gt;\nlabel alt",
        rendered.slice(),
    );

    const entities = try api.render("&#0; &#xD800; &#60;b&#62; &copy;");
    try std.testing.expectEqualStrings(
        "� � &lt;b&gt; &amp;copy;",
        entities.slice(),
    );

    const list = try api.render("3. third\n4. fourth");
    try std.testing.expect(std.mem.startsWith(u8, list.slice(), "3. third"));
    try std.testing.expect(std.mem.indexOf(u8, list.slice(), "4. fourth") !=
        null);

    const partial = try api.render("**unfinished");
    try std.testing.expectEqualStrings("**unfinished", partial.slice());
    const code = try api.render("```\n<b>not markup</b>\n```");
    try std.testing.expectEqualStrings(
        "<tt>&lt;b&gt;not markup&lt;/b&gt;\n</tt>",
        code.slice(),
    );
}
