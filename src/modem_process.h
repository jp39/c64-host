/* Project-owned process helpers; implementation is MIT-licensed. */
#ifndef C64_MODEM_PROCESS_H
#define C64_MODEM_PROCESS_H

/* Returns a nonblocking private socket, or -1. No shell is involved. */
int c64_modem_spawn(const char *binary, int *pid);
/* 0: running, 1: reaped, -1: uncertain/error. Never waits. */
int c64_modem_poll(int pid);
/* Shutdown only: bounded TERM grace, then KILL and reap. */
void c64_modem_stop(int pid);

#endif
