pub const c = @cImport({
    @cInclude("libretro.h");
    @cInclude("SDL.h");
    @cInclude("log_bridge.h");
    @cInclude("modem_process.h");
    @cInclude("sys/socket.h");
    @cInclude("signal.h");
    @cInclude("sys/stat.h");
    @cInclude("unistd.h");
});
