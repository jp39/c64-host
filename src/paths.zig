const std = @import("std");

/// Match agent/paths.ts and scripts/paths.py. XDG overrides must be absolute;
/// relative or empty values fall back to HOME per the XDG specification.
pub fn directory(
    allocator: std.mem.Allocator,
    variable: []const u8,
    fallback: []const u8,
) ![]const u8 {
    const override = std.process.getEnvVarOwned(allocator, variable) catch |err|
        switch (err) {
            error.EnvironmentVariableNotFound => null,
            else => return err,
        };
    defer if (override) |value| allocator.free(value);
    if (override) |value| {
        if (std.fs.path.isAbsolute(value)) {
            return std.fs.path.join(allocator, &.{ value, "c64-resident" });
        }
    }
    const home = try std.process.getEnvVarOwned(allocator, "HOME");
    defer allocator.free(home);
    if (!std.fs.path.isAbsolute(home)) return error.InvalidHomeDirectory;
    return std.fs.path.join(allocator, &.{ home, fallback, "c64-resident" });
}
