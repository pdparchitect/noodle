// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include <arpa/inet.h>
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "noodle-network.h"

static void check(int family, const char *address, bool drop)
{
    uint8_t frame[54] = {0};
    size_t length = family == AF_INET ? 34 : 54;

    frame[12] = family == AF_INET ? 0x08 : 0x86;
    frame[13] = family == AF_INET ? 0x00 : 0xdd;
    assert(inet_pton(family, address, frame + (family == AF_INET ? 30 : 38)) == 1);
    assert(noodle_drop_destination(frame, length) == drop);
    for (size_t i = 0; i < length; ++i) {
        assert(noodle_drop_destination(frame, i));
    }
}

int main(void)
{
    check(AF_INET, "0.0.0.0", true);
    check(AF_INET, "0.255.255.255", true);
    check(AF_INET, "127.0.0.1", true);
    check(AF_INET, "127.255.255.255", true);
    check(AF_INET, "10.0.2.3", false); /* Virtual DNS */
    check(AF_INET, "192.168.1.15", false);
    check(AF_INET, "1.1.1.1", false);

    check(AF_INET6, "::", true);
    check(AF_INET6, "::1", true);
    check(AF_INET6, "::ffff:0.0.0.0", true);
    check(AF_INET6, "::ffff:127.0.0.1", true);
    check(AF_INET6, "::ffff:ffff:ffff", true);
    check(AF_INET6, "fec0::3", false);
    check(AF_INET6, "fd00::1", false);
    check(AF_INET6, "2606:4700:4700::1111", false);
    check(AF_INET6, "ff02::1", false);

    const uint8_t arp[42] = { [12] = 0x08, [13] = 0x06 };
    assert(!noodle_drop_destination(arp, sizeof(arp)));
    return 0;
}
