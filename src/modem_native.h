/* Host-owned outbound modem, MIT-licensed. */
#ifndef C64_MODEM_NATIVE_H
#define C64_MODEM_NATIVE_H

struct c64_modem;
/* Private nonblocking IP232 socket; no network work on the caller thread. */
int c64_modem_start(struct c64_modem **device);
int c64_modem_running(struct c64_modem *device);
void c64_modem_terminate(struct c64_modem *device);
/* Shutdown only. DNS jobs own their memory and need not finish first. */
void c64_modem_stop(struct c64_modem *device);

#endif
