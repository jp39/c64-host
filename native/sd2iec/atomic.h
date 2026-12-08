/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef HOST_ATOMIC_H
#define HOST_ATOMIC_H
#include "system.h"
unsigned int host_irq_save(void);
void host_irq_restore(const unsigned int *state);
#define ATOMIC_RESTORESTATE unsigned int saved \
    __attribute__((cleanup(host_irq_restore))) = host_irq_save()
#define ATOMIC_FORCEON unsigned int saved \
    __attribute__((cleanup(host_irq_restore))) = (host_irq_save(), 1)
#define ATOMIC_BLOCK(type) for (type, once = 1; once; once = 0)
#endif
