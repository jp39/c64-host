#ifndef C64_HOST_LOG_BRIDGE_H
#define C64_HOST_LOG_BRIDGE_H
#include <libretro.h>
void host_core_log(enum retro_log_level level, const char *format, ...);
#endif
