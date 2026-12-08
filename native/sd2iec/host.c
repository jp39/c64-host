/* SPDX-License-Identifier: GPL-2.0-only
 *
 * Native SD2IEC hardware layer. All execution stays on the caller's thread.
 * Read-only FAT backing; only standard IEC and JiffyDOS are enabled.
 */
#define _XOPEN_SOURCE 700
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <ucontext.h>
#include "host.h"
#include "config.h"
#include "buffers.h"
#include "diskchange.h"
#include "diskio.h"
#include "doscmd.h"
#include "fastloader.h"
#include "eeprom-conf.h"
#include "fatops.h"
#include "filesystem.h"
#include "flags.h"
#include "iec.h"
#include "iec-bus.h"
#include "llfl-common.h"
#include "system.h"
#include "timer.h"

static ucontext_t caller, firmware;
static uint8_t stack[256 * 1024];
static const uint8_t *card;
static size_t card_size;
static uint64_t now, wake, timeout;
static uint8_t input = 15, output = 15;
static unsigned int interrupts = 1, atn_irq, pending_atn, in_irq;
static int opened, sleeping, failed, reboot;
volatile tick_t ticks;
volatile uint8_t active_keys;
volatile enum diskstates disk_state;
uint8_t rom_filename[ROM_NAME_LENGTH + 1];
uint32_t llfl_reference_time;
static uint64_t reference_ns;

void iec_atn_handler(void);

/* Only hardware-facing waits suspend. DOS and filesystem code run unchanged.
 * Inputs remain constant between caller-supplied IEC edges.
 */
static void wait_until(uint64_t ns) {
    wake = ns;
    if (swapcontext(&firmware, &caller) != 0)
        abort();
    if (pending_atn && interrupts && atn_irq && !in_irq) {
        pending_atn = 0;
        in_irq = 1;
        iec_atn_handler();
        in_irq = 0;
    }
}

iec_bus_t host_bus_read(void) {
    if (!in_irq)
        wait_until(now + 500);
    return input & output;
}

void host_set_line(unsigned int bit, unsigned int high) {
    if (high)
        output |= bit;
    else
        output &= ~bit;
}

void set_atn_irq(unsigned int enabled) { atn_irq = enabled; }
void disable_interrupts(void) { interrupts = 0; }
void enable_interrupts(void) { interrupts = 1; }
unsigned int host_irq_save(void) {
    unsigned int old = interrupts;
    interrupts = 0;
    return old;
}
void host_irq_restore(const unsigned int *state) { interrupts = *state; }
void system_sleep(void) {
    sleeping = 1;
    wait_until(UINT64_MAX);
    sleeping = 0;
}
void system_reset(void) {
    /* A firmware-requested reboot discards this coroutine, not the C64. */
    reboot = 1;
    for (;;)
        wait_until(now);
}
void iec_interface_init(void) {}
void delay_us(unsigned int us) { wait_until(now + (uint64_t)us * 1000); }
void delay_ms(unsigned int ms) { wait_until(now + (uint64_t)ms * 1000000); }
void start_timeout(unsigned int us) { timeout = now + (uint64_t)us * 1000; }
unsigned int has_timed_out(void) {
    wait_until(now + 500);
    return now >= timeout;
}

/* Configuration is volatile. No host configuration paths reach firmware. */
void read_configuration(void) {
    globalflags |= POSTMATCH;
    file_extension_mode = 1;
}
void write_configuration(void) {}

void disk_init(void) { disk_state = card ? DISK_OK : DISK_REMOVED; }
DSTATUS disk_initialize(BYTE drive) {
    return (drive || !card) ? STA_NODISK | STA_NOINIT : STA_PROTECT;
}
DSTATUS disk_status(BYTE drive) { return disk_initialize(drive); }
DRESULT disk_read(BYTE drive, BYTE *buffer, DWORD sector, BYTE count) {
    size_t sectors = card_size / 512;
    if (drive || !count || sector >= sectors || count > sectors - sector)
        return RES_PARERR;
    memcpy(buffer, card + (size_t)sector * 512, (size_t)count * 512);
    return RES_OK;
}
DRESULT disk_write(BYTE drive, const BYTE *buffer, DWORD sector, BYTE count) {
    (void)drive;
    (void)buffer;
    (void)sector;
    (void)count;
    return RES_WRPRT;
}
DRESULT disk_getinfo(BYTE drive, BYTE page, void *buffer) {
    if (drive || page)
        return RES_PARERR;
    diskinfo0_t info = {
        .validbytes = sizeof(info), .maxpage = 0,
        .disktype = DISK_TYPE_SD, .sectorsize = 2,
        .sectorcount = card_size / 512
    };
    memcpy(buffer, &info, sizeof(info));
    return RES_OK;
}

/* Reflected CRC-16 used for uploaded-loader identification (not CPU code). */
uint16_t crc16_update(uint16_t crc, uint8_t byte) {
    crc ^= byte;
    for (unsigned int i = 0; i < 8; ++i)
        crc = (crc >> 1) ^ ((crc & 1) ? 0xa001 : 0);
    return crc;
}

/* Fastloader timer unit is 100 ns, as in the upstream LPC port. */
void llfl_setup(void) {}
void llfl_teardown(void) {}
static void capture(void) {
    reference_ns = now;
    llfl_reference_time = now / 100;
}
void llfl_wait_clock(unsigned int high, llfl_atnabort_t abort_atn) {
    uint8_t bus;
    do {
        bus = host_bus_read();
    } while (!!(bus & IEC_BIT_CLOCK) != !!high &&
             !(abort_atn && !(bus & IEC_BIT_ATN)));
    capture();
}
void llfl_wait_data(unsigned int high, llfl_atnabort_t abort_atn) {
    uint8_t bus;
    do {
        bus = host_bus_read();
    } while (!!(bus & IEC_BIT_DATA) != !!high &&
             !(abort_atn && !(bus & IEC_BIT_ATN)));
    capture();
}
/* Jiffy schedules paired clock/data changes at the same deadline. For this
 * Jiffy-only port NO_WAIT advances too; the following WAIT is then
 * immediate, and the caller sees both outputs together.
 */
static void set_at(uint32_t time, unsigned int bit, unsigned int high) {
    uint64_t deadline = reference_ns + (uint64_t)time * 100;
    if (deadline > now)
        wait_until(deadline);
    host_set_line(bit, high);
}
void llfl_set_clock_at(uint32_t t, unsigned int h, llfl_wait_t wait) {
    (void)wait;
    set_at(t, IEC_BIT_CLOCK, h);
}
void llfl_set_data_at(uint32_t t, unsigned int h, llfl_wait_t wait) {
    (void)wait;
    set_at(t, IEC_BIT_DATA, h);
}
uint32_t llfl_read_bus_at(uint32_t time) {
    uint64_t deadline = reference_ns + (uint64_t)time * 100;
    if (deadline > now)
        wait_until(deadline);
    return input & output;
}
void llfl_generic_load_2bit(const generic_2bit_t *def, uint8_t byte) {
    byte ^= def->eorvalue;
    for (unsigned int i = 0; i < 4; ++i) {
        llfl_set_clock_at(def->pairtimes[i],
                         byte & (1 << def->clockbits[i]), NO_WAIT);
        llfl_set_data_at(def->pairtimes[i],
                        byte & (1 << def->databits[i]), WAIT);
    }
}
uint8_t llfl_generic_save_2bit(const generic_2bit_t *def) {
    uint8_t byte = 0;
    for (unsigned int i = 0; i < 4; ++i) {
        uint32_t bus = llfl_read_bus_at(def->pairtimes[i]);
        if (bus & IEC_BIT_CLOCK)
            byte |= 1 << def->clockbits[i];
        if (bus & IEC_BIT_DATA)
            byte |= 1 << def->databits[i];
    }
    return byte ^ def->eorvalue;
}

static void firmware_main(void) {
    buffers_init();
    iec_init();
    disk_init();
    read_configuration();
    filesystem_init(0);
    change_init();
    iec_mainloop();
}

static int valid_card(const uint8_t *image, size_t size) {
    return (!image && !size) ||
           (image && size >= 512 && !(size % 512) &&
            size <= 128 * 1024 * 1024);
}

int sd2iec_host_open(const uint8_t *image, size_t size) {
    if (opened || !valid_card(image, size))
        return -1;

    card = image;
    card_size = size;
    opened = 1;
    return sd2iec_host_reset();
}

int sd2iec_host_insert(const uint8_t *image, size_t size) {
    const uint8_t *previous = card;
    size_t previous_size = card_size;
    if (!opened || failed || !valid_card(image, size))
        return -1;

    card = image;
    card_size = size;
    if (sd2iec_host_reset() < 0) {
        /* No firmware has resumed; retain ownership of the previous bytes. */
        card = previous;
        card_size = previous_size;
        failed = 1;
        return -1;
    }
    return 0;
}

int sd2iec_host_reset(void) {
    if (!opened || failed || getcontext(&firmware) != 0)
        return -1;

    /* Reattaching the equipment or resetting the C64 restarts the bus and
     * mounts the configured card at its root. The immutable bytes survive.
     */
    now = wake = timeout = reference_ns = 0;
    input = output = 15;
    interrupts = 1;
    atn_irq = pending_atn = in_irq = sleeping = reboot = 0;
    ticks = active_keys = 0;
    command_length = 0;
    detected_loader = FL_NONE;
    globalflags = 0;
    memset(&iec_data, 0, sizeof(iec_data));
    firmware.uc_stack.ss_sp = stack;
    firmware.uc_stack.ss_size = sizeof(stack);
    firmware.uc_link = &caller;
    makecontext(&firmware, firmware_main, 0);
    return 0;
}

int sd2iec_host_step(uint64_t ns, uint8_t bus) {
    unsigned int resumes = 0;
    if (!opened || failed || ns < now)
        return -1;

    /* Run through the timestamp with the OLD inputs, then apply this edge.
     * The next step resumes polling with the new inputs. */
    while (wake <= ns) {
        /* Bound polling catch-up if C64 software abandons a transfer.
         * Never silently retry a failed native device.
         */
        if (++resumes > 200000) {
            failed = 1;
            return -1;
        }
        now = wake;
        ticks = now / 10000000;
        if (swapcontext(&caller, &firmware) != 0) {
            failed = 1;
            return -1;
        }
        if (reboot) {
            uint64_t restart_ns = now;
            if (sd2iec_host_reset() < 0)
                return -1;
            now = wake = restart_ns;
        }
    }
    if ((input & IEC_BIT_ATN) && !(bus & IEC_BIT_ATN)) {
        pending_atn = 1;
        if (sleeping)
            wake = ns;
    }
    input = bus;
    return output;
}
