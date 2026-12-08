/* SPDX-License-Identifier: GPL-2.0-only
 * Device-8 SD2IEC attachment. Included by c64iec.c, on the emulation thread.
 * Firmware and immutable card bytes belong to the host until VICE stops.
 */
#include "resources.h"
#include "machine.h"

static int sd_active, sd_failed, sd_configured;
static int sd_saved_tde, sd_saved_iec, sd_saved_trap;
static CLOCK sd_last_clock;
static uint64_t sd_cycles;
static uint8_t sd_output = 15;
static int (*sd_step)(uint64_t, uint8_t);
static int (*sd_reset)(void);

int c64_host_sd2iec_enabled(void) { return sd_active; }
int c64_host_sd2iec_output(void) { return sd_output; }
int retro_c64_host_sd2iec_failed(void) { return sd_failed; }

int retro_c64_host_sd2iec_configure(
    int (*step)(uint64_t, uint8_t), int (*reset)(void))
{
    if (sd_configured || !step || !reset)
        return -1;
    sd_step = step;
    sd_reset = reset;
    sd_configured = 1;
    return 0;
}

void retro_c64_host_sd2iec_media_changed(void)
{
    /* The host has explicitly inserted/ejected media and reset the firmware.
     * Match that new timeline without touching C64 RAM or other devices.
     */
    sd_last_clock = maincpu_clk;
    sd_cycles = 0;
    sd_output = 15;
    iec_update_ports();
}

int retro_c64_host_sd2iec_select(int selected)
{
    if ((selected != 0 && selected != 1) || sd_failed)
        return -1;
    if (selected == sd_active)
        return 0;
    if (!sd_configured)
        return -1;

    if (selected) {
        /* Read everything before the first mutation. Do not reset the C64,
         * change libretro's TDE option, or detach the remembered floppy.
         */
        if (resources_get_int("Drive8TrueEmulation", &sd_saved_tde) < 0 ||
            resources_get_int("BusDevice8", &sd_saved_iec) < 0 ||
            resources_get_int("TrapDevice8", &sd_saved_trap) < 0 ||
            sd_reset() < 0)
            return -1;
        sd_last_clock = maincpu_clk;
        sd_cycles = 0;
        sd_output = 15;
        sd_active = 1;
        if (resources_set_int("TrapDevice8", 0) < 0 ||
            resources_set_int("BusDevice8", 0) < 0 ||
            resources_set_int("Drive8TrueEmulation", 0) < 0)
            goto failed;
    } else {
        sd_active = 0;
        sd_output = 15;
        if (resources_set_int("Drive8TrueEmulation", sd_saved_tde) < 0 ||
            resources_set_int("BusDevice8", sd_saved_iec) < 0 ||
            resources_set_int("TrapDevice8", sd_saved_trap) < 0)
            goto failed;
        /* Restore the paused drive's own outputs, not the card's last byte. */
        iec_drive_write(iecbus.drv_data[8], 0);
    }
    iec_update_ports();
    return 0;

failed:
    /* State may have changed: surface uncertainty and stop, without retry. */
    sd_failed = 1;
    return -1;
}

static void sd_advance(CLOCK clock)
{
    uint64_t rate, ns;
    uint8_t external;
    unsigned int unit;
    int result;

    if (!sd_active || sd_failed)
        return;
    if (clock < sd_last_clock) {
        /* VICE resets its CPU clock after the deferred machine reset. */
        if (sd_reset() < 0)
            goto failed;
        sd_cycles = 0;
        sd_output = 15;
    } else {
        sd_cycles += clock - sd_last_clock;
    }
    sd_last_clock = clock;
    rate = machine_get_cycles_per_second();
    if (!rate)
        goto failed;
    ns = (sd_cycles / rate) * 1000000000 +
         (sd_cycles % rate) * 1000000000 / rate;

    /* Exclude our own output; the firmware applies its open-drain mask.
     * Other IEC devices and the computer still share the wired-AND bus.
     */
    external = iecbus.cpu_bus;
    for (unit = 4; unit < 8 + NUM_DISK_UNITS; ++unit)
        if (unit != 8)
            external &= iecbus.drv_bus[unit];
    result = sd_step(ns, 8 | ((iecbus.cpu_bus & 0x10) ? 1 : 0) |
                    ((external & 0x80) ? 2 : 0) |
                    ((external & 0x40) ? 4 : 0));
    if (result < 0)
        goto failed;
    sd_output = result;
    return;

failed:
    sd_failed = 1;
    sd_output = 15;
}

uint8_t c64_sd2iec_read(CLOCK clock)
{
    uint8_t result;
    if (!sd_active)
        return (*iecbus_callback_read)(clock);

    /* Advance other devices too; no native callback runs on a worker. */
    sd_advance(clock);
    result = (*iecbus_callback_read)(clock);
    sd_advance(clock);
    iec_update_ports();
    (void)result;
    return iecbus.cpu_port;
}

void c64_sd2iec_write(uint8_t data, CLOCK clock)
{
    sd_advance(clock);
    (*iecbus_callback_write)(data, clock);
    sd_advance(clock);
    if (sd_active)
        iec_update_ports();
}
