/* Zig cannot define a variadic function body. Keep that ABI adaptation here. */
#include "log_bridge.h"
#include <stdarg.h>
#include <stdio.h>

void host_core_log(enum retro_log_level level, const char *format, ...)
{
    if (level < RETRO_LOG_WARN || !format) return;
    va_list arguments;
    va_start(arguments, format);
    fputs("[VICE] ", stderr);
    vfprintf(stderr, format, arguments);
    va_end(arguments);
}
