/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef SD2IEC_HOST_H
#define SD2IEC_HOST_H
#include <stddef.h>
#include <stdint.h>
#define HOST_API __attribute__((visibility("default")))
/* Single instance, one calling thread. Borrowed image bytes must stay valid
 * until replacement or library unload. NULL/0 opens an empty slot.
 * Inputs/outputs are released-high ATN=1, DATA=2, CLK=4, SRQ=8.
 * One open per loaded library; no silent restart or mutation retry.
 */
HOST_API int sd2iec_host_open(const uint8_t *image, size_t size);
/* NULL/0 means an empty card slot. Replacement discards pending bus work. */
HOST_API int sd2iec_host_insert(const uint8_t *image, size_t size);
HOST_API int sd2iec_host_reset(void);
/* Returns released-high output bits, or -1 on a sticky execution failure. */
HOST_API int sd2iec_host_step(uint64_t ns, uint8_t input);
#endif
