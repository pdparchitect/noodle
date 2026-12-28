// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef NOODLE_LINK_NETWORK_IO_H
#define NOODLE_LINK_NETWORK_IO_H
#include <stddef.h>
#include <stdint.h>
typedef struct nln_udp nln_udp;
/// IPv4 datagrams for router protocols. `local` restricts the source interface; `peer` connects without sending.
nln_udp *nln_udp_open(const char *local, const char *peer, uint16_t port);
void nln_udp_close(nln_udp *socket);
int nln_udp_send(nln_udp *socket, const void *bytes, size_t count, const char *host, uint16_t port);
ptrdiff_t nln_udp_receive(nln_udp *socket, void *bytes, size_t capacity, int timeout_ms);
int nln_udp_local(nln_udp *socket, char *address, size_t capacity);
/// Windows adapter gateway lookup, for the selected local IP or the OS's default IPv4 route.
int nln_windows_gateway(const char *local, char *address, size_t capacity);
#endif
