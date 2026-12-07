/* MIT-licensed host adapter for VICE's RS-232 driver interface.
 * This replaces only the socket backend, not the emulated serial hardware.
 * All entry points run on the emulation thread. The host owns the socket.
 */
#include "vice.h"
#include <errno.h>
#include <stdint.h>
#include <sys/socket.h>
#include "resources.h"
#include "rs232.h"
#include "rs232net.h"

static int transport = -1;
static int failed;
static int opened;
static int escape;
static int carrier;
static int ringing;
static int dtr;

static int emit(const uint8_t *bytes, int count)
{
    if (transport < 0 || failed) return -1;
    int n = send(transport, bytes, count, MSG_DONTWAIT | MSG_NOSIGNAL);
    /* A full queue is a visible transport failure, never a hidden retry or
     * silent byte loss. Two-byte frames fit atomically in the local socket
     * in normal operation; any short send invalidates the link too. */
    if (n != count) failed = 1;
    return failed ? -1 : 0;
}

int c64_host_modem_attach(int fd)
{
    transport = fd;
    failed = opened = escape = carrier = ringing = dtr = 0;
    if (resources_set_int("RsUserBaud", 1200) < 0 ||
        resources_set_int("RsUserDev", 0) < 0 ||
        resources_set_int("RsUserUP9600", 0) < 0 ||
        resources_set_int("UserportDevice", fd < 0 ? 0 : 2) < 0) {
        transport = -1;
        return -1;
    }
    return 0;
}

int c64_host_modem_failed(void) { return failed; }
int rs232net_resources_init(void) { return 0; }
void rs232net_resources_shutdown(void) {}
int rs232net_cmdline_options_init(void) { return 0; }
void rs232net_init(void) {}

int rs232net_open(int device)
{
    if (device != 0 || transport < 0 || failed) return -1;
    opened = 1;
    return 0;
}

void rs232net_close(int fd)
{
    (void)fd;
    if (opened && dtr) {
        const uint8_t down[] = {255, 0};
        emit(down, 2);
    }
    opened = escape = carrier = ringing = dtr = 0;
}

void rs232net_reset(void) { rs232net_close(0); }

int rs232net_putc(int fd, uint8_t byte)
{
    (void)fd;
    if (!opened) return -1;
    const uint8_t bytes[] = {byte, byte};
    return emit(bytes, byte == 255 ? 2 : 1);
}

int rs232net_getc(int fd, uint8_t *byte)
{
    (void)fd;
    if (!opened || transport < 0 || failed) return 0;
    /* Keep work bounded even if the peer supplies only control frames.
     * Preserve an escape prefix across empty reads and separate calls. */
    for (int i = 0; i < 64; ++i) {
        uint8_t value;
        int n = recv(transport, &value, 1, MSG_DONTWAIT);
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK ||
                      errno == EINTR)) return 0;
        if (n != 1) {
            failed = 1;
            return 0;
        }
        if (escape) {
            escape = 0;
            if (value == 255) {
                *byte = value;
                return 1;
            }
            carrier = value & 1;
            ringing = value & 2;
        } else if (value == 255) {
            escape = 1;
        } else {
            *byte = value;
            return 1;
        }
    }
    return 0;
}

int rs232net_set_status(int fd, enum rs232handshake_out status)
{
    (void)fd;
    int next = !!(status & RS232_HSO_DTR);
    if (next != dtr) {
        const uint8_t bytes[] = {255, next};
        if (emit(bytes, 2) < 0) return -1;
    }
    dtr = next;
    return 0;
}

enum rs232handshake_in rs232net_get_status(int fd)
{
    (void)fd;
    if (transport < 0 || failed) return 0;
    return RS232_HSI_CTS | RS232_HSI_DSR |
        (carrier && dtr ? RS232_HSI_DCD : 0) |
        (ringing ? RS232_HSI_RI : 0);
}
