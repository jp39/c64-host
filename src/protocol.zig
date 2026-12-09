const std = @import("std");

pub const SidMode = enum { mirror, dual };

pub const Op = enum {
    observe,
    listen,
    screen_text,
    commentary,
    list_disks,
    status,
    power_off,
    command_status,
    type,
    keys,
    joystick,
    insert_disk,
    select_drive,
    set_sid_mode,
    label_disk,
    eject_disk,
    reset,
};

/// Nullable fields let validation reject parameters for the wrong operation.
pub const Request = struct {
    version: u8 = 1,
    id: u64,
    op: Op,
    audio_ms: ?u32 = null,
    history_ms: ?u32 = null,
    frames: ?u8 = null,
    audio: ?bool = null,
    command_id: ?[]const u8 = null,
    target_pid: ?i32 = null,
    text: ?[]const u8 = null,
    model: ?[]const u8 = null,
    reply: ?u64 = null,
    down: ?[]const []const u8 = null,
    up: ?[]const []const u8 = null,
    release_all: ?bool = null,
    duration_ms: ?u32 = null,
    port: ?u8 = null,
    buttons: ?[]const []const u8 = null,
    disk_id: ?[]const u8 = null,
    readonly: ?bool = null,
    label: ?[]const u8 = null,
    drive: ?@import("sdcard.zig").Device = null,
    mode: ?SidMode = null,

    pub fn audioMs(self: Request) !u32 {
        if (self.version != 1) return error.UnsupportedVersion;
        if (self.history_ms) |ms| {
            return if (self.audio == true) ms else 0;
        }
        const ms = self.audio_ms orelse
            @as(u32, if (self.op == .listen) 3000 else 0);
        if (ms > 5000 or (self.op == .listen and ms == 0)) {
            return error.InvalidAudioWindow;
        }
        return ms;
    }

    pub fn validate(self: Request) !void {
        if (self.version != 1) return error.UnsupportedVersion;
        const names = .{
            "audio_ms",
            "history_ms",
            "frames",
            "audio",
            "command_id",
            "target_pid",
            "text",
            "model",
            "reply",
            "down",
            "up",
            "release_all",
            "duration_ms",
            "port",
            "buttons",
            "disk_id",
            "readonly",
            "label",
            "drive",
            "mode",
        };
        const allowed: []const []const u8 = switch (self.op) {
            .observe => &.{ "audio_ms", "history_ms", "frames", "audio" },
            .listen => &.{"audio_ms"},
            .screen_text, .list_disks, .status => &.{},
            .power_off => &.{"target_pid"},
            .command_status, .eject_disk, .reset => &.{"command_id"},
            .type => &.{ "command_id", "text" },
            .commentary => &.{ "text", "model", "reply" },
            .keys => &.{
                "command_id", "down", "up", "release_all", "duration_ms",
            },
            .joystick => &.{
                "command_id", "port", "buttons", "duration_ms",
            },
            .insert_disk => &.{ "command_id", "disk_id", "readonly" },
            .label_disk => &.{ "command_id", "disk_id", "label" },
            .select_drive => &.{ "command_id", "drive" },
            .set_sid_mode => &.{ "command_id", "mode" },
        };
        if (self.history_ms != null or self.frames != null or
            self.audio != null)
        {
            const ms = self.history_ms orelse
                return error.InvalidHistoryWindow;
            const count = self.frames orelse
                return error.InvalidHistoryWindow;
            if (ms == 0 or ms > @import("history.zig").max_ms or
                count == 0 or count > @import("history.zig").max_frames or
                self.audio_ms != null) return error.InvalidHistoryWindow;
        }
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
