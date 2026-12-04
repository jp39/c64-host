const std = @import("std");

/// API fields use @TypeOf(&c.function), so C headers own the signatures.
pub fn open(comptime Api: type, path: []const u8) !Api {
    var result: Api = undefined;
    result.library = try std.DynLib.open(path);
    errdefer result.library.close();

    // Resolve every function once. No symbol lookup occurs in frame callbacks.
    inline for (std.meta.fields(Api)) |field| {
        if (comptime !std.mem.eql(u8, field.name, "library")) {
            const name = field.name ++ "\x00";
            @field(result, field.name) = result.library.lookup(
                field.type,
                name,
            ) orelse {
                std.log.err("Missing symbol {s} in {s}", .{ field.name, path });
                return error.MissingSymbol;
            };
        }
    }

    return result;
}
