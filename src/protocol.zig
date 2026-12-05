const std = @import("std");
const audio = @import("audio.zig");

pub const Op = enum {
    observe,
    listen,
    screen_text,
    list_disks,
    status,
    power_off,
    command_status,
    type,
    keys,
    joystick,
    insert_disk,
    eject_disk,
    reset,
};

/// Nullable fields let validation reject parameters for the wrong operation.
pub const Request = struct {
    version: u8 = 1,
    id: u64,
    op: Op,
    audio_ms: ?u32 = null,
    command_id: ?[]const u8 = null,
    target_pid: ?i32 = null,
    text: ?[]const u8 = null,
    down: ?[]const []const u8 = null,
    up: ?[]const []const u8 = null,
    release_all: ?bool = null,
    duration_ms: ?u32 = null,
    port: ?u8 = null,
    buttons: ?[]const []const u8 = null,
    disk_id: ?[]const u8 = null,
    readonly: ?bool = null,

    pub fn audioMs(self: Request) !u32 {
        if (self.version != 1) return error.UnsupportedVersion;
        const ms = self.audio_ms orelse
            @as(u32, if (self.op == .listen) 3000 else 0);
        if (ms > audio.max_ms or (self.op == .listen and ms == 0)) {
            return error.InvalidAudioWindow;
        }
        return ms;
    }

    pub fn validate(self: Request) !void {
        if (self.version != 1) return error.UnsupportedVersion;
        const names = .{
            "audio_ms",
            "command_id",
            "target_pid",
            "text",
            "down",
            "up",
            "release_all",
            "duration_ms",
            "port",
            "buttons",
            "disk_id",
            "readonly",
        };
        const allowed: []const []const u8 = switch (self.op) {
            .observe, .listen => &.{"audio_ms"},
            .screen_text, .list_disks, .status => &.{},
            .power_off => &.{"target_pid"},
            .command_status, .eject_disk, .reset => &.{"command_id"},
            .type => &.{ "command_id", "text" },
            .keys => &.{
                "command_id", "down", "up", "release_all", "duration_ms",
            },
            .joystick => &.{
                "command_id", "port", "buttons", "duration_ms",
            },
            .insert_disk => &.{ "command_id", "disk_id", "readonly" },
        };
        inline for (names) |name| {
            if (@field(self, name) != null and !matches(name, allowed)) {
                return error.InvalidFields;
            }
        }
    }
};

fn matches(name: []const u8, choices: []const []const u8) bool {
    for (choices) |choice| if (std.mem.eql(u8, name, choice)) return true;
    return false;
}
