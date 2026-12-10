/* Independently implemented host modem. MIT-licensed; no tcpser code.
 * Only this worker touches modem state or network sockets. The emulation
 * thread uses the bounded, nonblocking socket in vice_modem.c.
 */
#define _POSIX_C_SOURCE 200809L
#include "modem_native.h"
#include <ctype.h>
#include <errno.h>
#include <netdb.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define CAPACITY 65536

struct queue {
    unsigned char data[CAPACITY];
    size_t used;
};

/* A stuck libc resolver cannot block frames or shutdown. At most one DNS
 * job exists per modem. It holds no host pointer, socket, or disk lock.
 * Release/acquire publishes its result; references protect its lifetime.
 */
struct lookup {
    atomic_int refs, done;
    struct addrinfo *addresses;
    char host[256], service[6];
    unsigned epoch;
};

struct c64_modem {
    pthread_t thread;
    atomic_int running, stopping;
    int local, network, connecting;
    struct queue serial, outgoing;
    struct lookup *lookup;
    struct addrinfo *candidate;
    unsigned epoch;
    int lookup_taken;
    int dialing, online, escaped, dtr, ip_escape;
    int echo, quiet, verbose, dtr_mode, telnet;
    unsigned s2, s7, s12;
    int telnet_state, telnet_command;
    unsigned char local_options[256], remote_options[256];
    unsigned char command[512];
    size_t length;
    int overflow, pluses;
    uint64_t last_data, plus_time, deadline;
};

static uint64_t milliseconds(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static int append(struct queue *q, unsigned char byte)
{
    if (q->used == CAPACITY) return -1;
    q->data[q->used++] = byte;
    return 0;
}

static int serial_byte(struct c64_modem *m, unsigned char byte)
{
    if (append(&m->serial, byte) < 0) return -1;
    return byte == 255 ? append(&m->serial, byte) : 0;
}

static int text(struct c64_modem *m, const char *value)
{
    while (*value) {
        if (serial_byte(m, (unsigned char)*value++) < 0) return -1;
    }
    return 0;
}

static int carrier(struct c64_modem *m, int value)
{
    if (append(&m->serial, 255) < 0) return -1;
    return append(&m->serial, value);
}

static int result(struct c64_modem *m, int code)
{
    static const char *const names[] = {
        "OK", "CONNECT 1200", "RING", "NO CARRIER", "ERROR"
    };
    if (m->quiet) return 0;
    if (m->verbose) {
        if (text(m, "\r\n") < 0 || text(m, names[code]) < 0) return -1;
        return text(m, "\r\n");
    }
    /* Hayes numeric CONNECT 1200 is 5, not CONNECT's base code 1. */
    char number[] = {(char)('0' + (code == 1 ? 5 : code)), '\r', 0};
    return text(m, number);
}

static void defaults(struct c64_modem *m)
{
    m->echo = 0;
    m->quiet = 0;
    m->verbose = 1;
    m->dtr_mode = 2;
    m->telnet = 1;
    m->s2 = '+';
    m->s7 = 30;
    m->s12 = 50;
}

static int disconnect(struct c64_modem *m, int report)
{
    int active = m->online || m->dialing;
    if (m->network >= 0) close(m->network);
    m->network = -1;
    m->online = m->dialing = m->connecting = m->escaped = 0;
    m->pluses = m->telnet_state = 0;
    memset(m->local_options, 0, sizeof(m->local_options));
    memset(m->remote_options, 0, sizeof(m->remote_options));
    m->outgoing.used = 0;
    m->candidate = NULL;
    ++m->epoch;
    if (carrier(m, 0) < 0) return -1;
    return active && report ? result(m, 3) : 0;
}

static void lookup_release(struct lookup *job)
{
    if (atomic_fetch_sub(&job->refs, 1) == 1) {
        if (job->addresses) freeaddrinfo(job->addresses);
        free(job);
    }
}

static void *resolve(void *arg)
{
    struct lookup *job = arg;
    const struct addrinfo hints = {
        .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM
    };
    getaddrinfo(job->host, job->service, &hints, &job->addresses);
    atomic_store_explicit(&job->done, 1, memory_order_release);
    lookup_release(job);
    return NULL;
}

static int dial(struct c64_modem *m, const char *destination)
{
    if (m->online || m->dialing || m->lookup) return result(m, 4);
    struct lookup *job = calloc(1, sizeof(*job));
    if (!job) return -1;
    const char *host = destination, *port = "23";
    size_t length;
    if (*host == '[') {
        ++host;
        const char *end = strchr(host, ']');
        if (!end || (end[1] && end[1] != ':')) goto invalid;
        length = (size_t)(end - host);
        if (end[1]) port = end + 2;
    } else {
        const char *colon = strchr(host, ':');
        length = colon ? (size_t)(colon - host) : strlen(host);
        if (colon) port = colon + 1;
    }
    if (!length || length >= sizeof(job->host) || !*port) goto invalid;
    unsigned number = 0;
    for (const char *p = port; *p; ++p) {
        if (!isdigit((unsigned char)*p) || number > 6553) goto invalid;
        number = number * 10 + (unsigned)(*p - '0');
    }
    if (!number || number > 65535) goto invalid;
    memcpy(job->host, host, length);
    snprintf(job->service, sizeof(job->service), "%u", number);
    job->epoch = ++m->epoch;
    atomic_init(&job->refs, 2);
    atomic_init(&job->done, 0);
    pthread_attr_t attributes;
    if (pthread_attr_init(&attributes) != 0) goto invalid;
    if (pthread_attr_setdetachstate(&attributes,
                                    PTHREAD_CREATE_DETACHED) != 0) {
        pthread_attr_destroy(&attributes);
        goto invalid;
    }
    pthread_t thread;
    int error = pthread_create(&thread, &attributes, resolve, job);
    pthread_attr_destroy(&attributes);
    if (error) goto invalid;
    m->lookup = job;
    m->lookup_taken = 0;
    m->dialing = 1;
    m->deadline = milliseconds() + m->s7 * 1000;
    return 0;
invalid:
    free(job);
    return result(m, 4);
}

static int connected(struct c64_modem *m)
{
    m->connecting = m->dialing = 0;
    m->online = 1;
    m->last_data = milliseconds();
    if (carrier(m, 1) < 0) return -1;
    return result(m, 1);
}

/* Each address is attempted once; never reconnect or redial a lost call. */
static int connect_next(struct c64_modem *m)
{
    if (m->network >= 0) close(m->network);
    m->network = -1;
    m->connecting = 0;
    if (!m->candidate) return disconnect(m, 1);
    struct addrinfo *address = m->candidate;
    m->candidate = address->ai_next;
    m->network = socket(address->ai_family,
                        SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (m->network < 0) return 0;
    int rc = connect(m->network, address->ai_addr, address->ai_addrlen);
    if (!rc) return connected(m);
    if (errno == EINPROGRESS) {
        m->connecting = 1;
        return 0;
    }
    close(m->network);
    m->network = -1;
    return 0;
}

static int number(const unsigned char **cursor, unsigned *value)
{
    const unsigned char *p = *cursor;
    *value = 0;
    if (!isdigit(*p)) return -1;
    while (isdigit(*p)) {
        if (*value > 6553) return -1;
        *value = *value * 10 + (*p++ - '0');
    }
    *cursor = p;
    return 0;
}

static int command(struct c64_modem *m)
{
    m->command[m->length] = 0;
    const unsigned char *p = m->command;
    if (toupper(p[0]) != 'A' || toupper(p[1]) != 'T') return result(m, 4);
    p += 2;
    while (*p) {
        unsigned value = 0, reg;
        int c = toupper(*p++);
        if (c == ' ') continue;
        if (c == 'D') {
            if (toupper(*p) == 'T' || toupper(*p) == 'P') ++p;
            return dial(m, (const char *)p);
        }
        if (c == 'A') return result(m, 3);
        if (c == 'O') {
            if (*p == '0') ++p;
            if (*p || !m->online) return result(m, 3);
            m->escaped = 0;
            m->last_data = milliseconds();
            return result(m, 1);
        }
        if (c == 'H' || c == 'Z') {
            if (*p == '0') ++p;
            if (disconnect(m, 0) < 0) return -1;
            if (c == 'Z') defaults(m);
            continue;
        }
        if (c == 'I') {
            if (*p == '0') ++p;
            if (text(m, "\r\nC64 HOST MODEM\r\n") < 0) return -1;
            continue;
        }
        if (c == '&') {
            c = toupper(*p++);
            if (!c) return result(m, 4);
            if (c == 'F') {
                if (*p == '0') ++p;
                if (disconnect(m, 0) < 0) return -1;
                defaults(m);
                continue;
            }
            if (number(&p, &value) < 0) return result(m, 4);
            if (c == 'D' && (value == 0 || value == 2)) {
                m->dtr_mode = (int)value;
            } else if (!((c == 'C' && value == 1) ||
                         (c == 'K' && value == 0))) return result(m, 4);
            continue;
        }
        if (c == '+' && !strncmp((const char *)p, "NET=", 4)) {
            p += 4;
            if (number(&p, &value) < 0 || value > 1 || m->online) {
                return result(m, 4);
            }
            m->telnet = (int)value;
            continue;
        }
        if (c == 'S') {
            if (number(&p, &reg) < 0) return result(m, 4);
            unsigned *setting = reg == 2 ? &m->s2 : reg == 7 ? &m->s7 :
                reg == 12 ? &m->s12 : NULL;
            if (*p == '?') {
                ++p;
                if (!setting && reg != 0) return result(m, 4);
                char output[16];
                snprintf(output, sizeof(output), "\r\n%03u\r\n",
                         setting ? *setting : 0);
                if (text(m, output) < 0) return -1;
            } else if (*p++ != '=' || number(&p, &value) < 0 ||
                       value > 255 || (!setting && (reg || value)) ||
                       (reg == 7 && !value)) return result(m, 4);
            else if (setting) *setting = value;
            continue;
        }
        if (number(&p, &value) < 0) return result(m, 4);
        if (c == 'E' && value <= 1) m->echo = (int)value;
        else if (c == 'Q' && value <= 1) m->quiet = (int)value;
        else if (c == 'V' && value <= 1) m->verbose = (int)value;
        else if (c != 'X' || value > 4) return result(m, 4);
    }
    return result(m, 0);
}

static int network_byte(struct c64_modem *m, unsigned char byte)
{
    if (append(&m->outgoing, byte) < 0) return -1;
    return m->telnet && byte == 255 ? append(&m->outgoing, byte) : 0;
}

static int flush_pluses(struct c64_modem *m)
{
    while (m->pluses) {
        --m->pluses;
        if (network_byte(m, (unsigned char)m->s2) < 0) return -1;
    }
    return 0;
}

static int input(struct c64_modem *m, unsigned char byte, uint64_t now)
{
    if (m->online && !m->escaped) {
        uint64_t guard = m->s12 * 20;
        if (m->s2 < 128 && byte == m->s2 && m->pluses < 3 &&
            (m->pluses || now - m->last_data >= guard)) {
            ++m->pluses;
            m->plus_time = now;
        } else {
            if (flush_pluses(m) < 0 || network_byte(m, byte) < 0) return -1;
        }
        m->last_data = now;
        return 0;
    }
    if (m->dialing) {
        /* Any DTE byte aborts a pending call, as on a physical modem. */
        return disconnect(m, 1);
    }
    if (m->echo && serial_byte(m, byte) < 0) return -1;
    if (byte == '\n') return 0;
    if (byte == '\r') {
        int rc = m->overflow ? result(m, 4) :
            m->length ? command(m) : 0;
        m->length = 0;
        m->overflow = 0;
        return rc;
    }
    if (byte == 8 || byte == 127) {
        if (m->length) --m->length;
    } else if (m->length < sizeof(m->command) - 1) {
        m->command[m->length++] = byte;
    } else m->overflow = 1;
    return 0;
}

static int serial_input(struct c64_modem *m, unsigned char byte, uint64_t now)
{
    if (m->ip_escape) {
        m->ip_escape = 0;
        if (byte == 255) return input(m, byte, now);
        int dtr = byte & 1;
        if (m->dtr && !dtr) {
            m->length = m->overflow = 0;
            if (m->dtr_mode == 2 && disconnect(m, 1) < 0) return -1;
        }
        m->dtr = dtr;
        return 0;
    }
    if (byte == 255) m->ip_escape = 1;
    else return input(m, byte, now);
    return 0;
}

/* Minimal binary Telnet: refuse unsupported options, accept BINARY and
 * suppress-go-ahead, discard subnegotiation, preserve escaped IAC bytes.
 * No terminal traffic or credentials are logged.
 */
static int remote_input(struct c64_modem *m, unsigned char byte)
{
    if (!m->telnet) return serial_byte(m, byte);
    switch (m->telnet_state) {
    case 0:
        if (byte == 255) m->telnet_state = 1;
        else return serial_byte(m, byte);
        break;
    case 1:
        m->telnet_state = 0;
        if (byte == 255) return serial_byte(m, byte);
        if (byte == 250) m->telnet_state = 3;
        else if (byte >= 251 && byte <= 254) {
            m->telnet_command = byte;
            m->telnet_state = 2;
        }
        break;
    case 2: {
        m->telnet_state = 0;
        int cmd = m->telnet_command;
        unsigned char *enabled = cmd == 251 || cmd == 252 ?
            &m->remote_options[byte] : &m->local_options[byte];
        int wants = cmd == 251 || cmd == 253;
        int supported = byte == 0 || byte == 3;
        int next = wants && supported;
        if (next == *enabled && (!wants || supported)) break;
        *enabled = (unsigned char)next;
        int reply = cmd == 251 || cmd == 252 ? (next ? 253 : 254) :
            (next ? 251 : 252);
        if (append(&m->outgoing, 255) < 0 ||
            append(&m->outgoing, (unsigned char)reply) < 0 ||
            append(&m->outgoing, byte) < 0) return -1;
        break;
    }
    case 3:
        if (byte == 255) m->telnet_state = 4;
        break;
    case 4:
        m->telnet_state = byte == 240 ? 0 : 3;
        break;
    }
    return 0;
}

static int flush(int fd, struct queue *q)
{
    if (!q->used) return 0;
    ssize_t n = send(fd, q->data, q->used, MSG_NOSIGNAL | MSG_DONTWAIT);
    if (n < 0) {
        return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ?
            0 : -1;
    }
    if (!n) return -1;
    q->used -= (size_t)n;
    memmove(q->data, q->data + n, q->used);
    return 0;
}

static int tick(struct c64_modem *m, uint64_t now)
{
    if (m->lookup && atomic_load_explicit(&m->lookup->done,
                                         memory_order_acquire)) {
        if (!m->lookup_taken && m->dialing &&
            m->lookup->epoch == m->epoch) {
            m->lookup_taken = 1;
            m->candidate = m->lookup->addresses;
            if (connect_next(m) < 0) return -1;
        }
        if (!m->dialing) {
            lookup_release(m->lookup);
            m->lookup = NULL;
        }
    }
    if (m->dialing && now >= m->deadline) return disconnect(m, 1);
    if (m->dialing && m->network < 0 && m->lookup &&
        atomic_load_explicit(&m->lookup->done, memory_order_acquire)) {
        if (connect_next(m) < 0) return -1;
    }
    if (m->pluses && now - m->plus_time >= m->s12 * 20) {
        if (m->pluses == 3) {
            m->pluses = 0;
            m->escaped = 1;
            return result(m, 0);
        }
        return flush_pluses(m);
    }
    return 0;
}

static void *run(void *arg)
{
    struct c64_modem *m = arg;
    while (!atomic_load(&m->stopping)) {
        uint64_t now = milliseconds();
        if (tick(m, now) < 0) break;
        struct pollfd fds[] = {
            {m->local, POLLIN | (m->serial.used ? POLLOUT : 0), 0},
            {m->network, (m->online && !m->escaped &&
                         m->serial.used < CAPACITY - 2048 ? POLLIN : 0) |
                (m->connecting || m->outgoing.used ? POLLOUT : 0), 0}
        };
        if (poll(fds, 2, 20) < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) break;
        if ((fds[0].revents & POLLOUT) && flush(m->local, &m->serial) < 0) {
            break;
        }
        unsigned char bytes[512];
        if (fds[0].revents & POLLIN) {
            ssize_t n = recv(m->local, bytes, sizeof(bytes), MSG_DONTWAIT);
            if (n <= 0) {
                if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                break;
            }
            int error = 0;
            for (ssize_t i = 0; i < n; ++i) {
                if (serial_input(m, bytes[i], milliseconds()) < 0) {
                    error = 1;
                    break;
                }
            }
            if (error) break;
            /* A DTR frame or command may have replaced the network fd. */
            continue;
        }
        if (m->connecting && fds[1].revents) {
            int error = 0;
            socklen_t length = sizeof(error);
            if (getsockopt(m->network, SOL_SOCKET, SO_ERROR,
                           &error, &length) < 0 || error) {
                if (connect_next(m) < 0) break;
            } else if (connected(m) < 0) break;
            continue;
        }
        if (fds[1].revents & POLLIN) {
            ssize_t n = recv(m->network, bytes, sizeof(bytes), MSG_DONTWAIT);
            if (n <= 0) {
                if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                if (disconnect(m, 1) < 0) break;
            } else {
                int error = 0;
                for (ssize_t i = 0; i < n; ++i) {
                    if (remote_input(m, bytes[i]) < 0) { error = 1; break; }
                }
                if (error) break;
            }
        } else if (fds[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            if (disconnect(m, 1) < 0) break;
        }
        if (m->network >= 0 && (fds[1].revents & POLLOUT) &&
            flush(m->network, &m->outgoing) < 0 && disconnect(m, 1) < 0) {
            break;
        }
    }
    if (m->network >= 0) close(m->network);
    if (m->lookup) lookup_release(m->lookup);
    shutdown(m->local, SHUT_RDWR);
    atomic_store(&m->running, 0);
    return NULL;
}

int c64_modem_start(struct c64_modem **device)
{
    struct c64_modem *m = calloc(1, sizeof(*m));
    if (!m) return -1;
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC,
                   0, pair) < 0) { free(m); return -1; }
    m->local = pair[1];
    m->network = -1;
    defaults(m);
    atomic_init(&m->running, 1);
    atomic_init(&m->stopping, 0);
    if (pthread_create(&m->thread, NULL, run, m) != 0) {
        close(pair[0]);
        close(pair[1]);
        free(m);
        return -1;
    }
    *device = m;
    return pair[0];
}

int c64_modem_running(struct c64_modem *m)
{
    return atomic_load(&m->running);
}

void c64_modem_terminate(struct c64_modem *m)
{
    atomic_store(&m->stopping, 1);
    shutdown(m->local, SHUT_RDWR);
}

void c64_modem_stop(struct c64_modem *m)
{
    c64_modem_terminate(m);
    pthread_join(m->thread, NULL);
    close(m->local);
    free(m);
}
