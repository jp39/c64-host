pub const c = @cImport({
    @cInclude("libretro.h");
    @cInclude("SDL.h");
    @cInclude("log_bridge.h");
    @cInclude("signal.h");
    @cInclude("sys/stat.h");
    @cInclude("unistd.h");
});
