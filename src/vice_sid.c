/* MIT: host-owned SID switch, included by the patched VICE SID module.
 * Both chips stay installed. Only CPU register routing changes; switching
 * never replays registers, resets oscillators, or waits for playback.
 */
static int c64_host_sid_dual;

__attribute__((visibility("default")))
int retro_c64_host_sid_mode(int dual)
{
    if (dual != 0 && dual != 1) {
        return -1;
    }
    c64_host_sid_dual = dual;
    return 0;
}

static int c64_host_sid_chip(int chip)
{
    return !c64_host_sid_dual && chip == 1 ? 0 : chip;
}

static void c64_host_sid_store(uint16_t addr, uint8_t byte, int chip)
{
    if (!c64_host_sid_dual && chip <= 1) {
        /* Match ordinary SID aliases, including $D420, in mirror mode.
         * Reads still come from the primary chip, avoiding bus conflicts.
         */
        sid_store_chip(addr, byte, 0);
        sid_store_chip(addr, byte, 1);
    } else {
        sid_store_chip(addr, byte, chip);
    }
}
