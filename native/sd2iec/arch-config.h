/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef HOST_ARCH_CONFIG_H
#define HOST_ARCH_CONFIG_H
#include <stdint.h>
typedef uint8_t iec_bus_t;
typedef uint8_t rawbutton_t;
#define IEC_BIT_ATN 1
#define IEC_BIT_DATA 2
#define IEC_BIT_CLOCK 4
#define IEC_BIT_SRQ 8
#define IEC_INPUT host_bus_read()
#define IEC_ATN_HANDLER void iec_atn_handler(void)
#define IEC_SEPARATE_OUT
#define BUTTON_NEXT 1
#define BUTTON_PREV 2
#define BUTTON_HOME 4
#define BUTTON_SLEEP 8
#define VERSION "1.0.0-host"
iec_bus_t host_bus_read(void);
void host_set_line(unsigned int bit, unsigned int high);
void set_atn_irq(unsigned int enabled);
static inline void set_data(unsigned int high) {
    host_set_line(IEC_BIT_DATA, high);
}
static inline void set_clock(unsigned int high) {
    host_set_line(IEC_BIT_CLOCK, high);
}
static inline void set_srq(unsigned int high) {
    host_set_line(IEC_BIT_SRQ, high);
}
static inline uint8_t device_hw_address(void) { return 8; }
static inline void device_hw_address_init(void) {}
static inline void iec_interrupts_init(void) {}
static inline rawbutton_t buttons_read(void) { return 255; }
static inline void buttons_init(void) {}
static inline void set_busy_led(uint8_t state) { (void)state; }
static inline void set_dirty_led(uint8_t state) { (void)state; }
static inline void toggle_dirty_led(void) {}
#endif
