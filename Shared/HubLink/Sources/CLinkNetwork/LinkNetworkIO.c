// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "LinkNetworkIO.h"
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
typedef SOCKET nln_handle;
#define NLN_BAD INVALID_SOCKET
#define nln_close closesocket
typedef int nln_socklen;
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <poll.h>
#include <unistd.h>
typedef int nln_handle;
#define NLN_BAD (-1)
#define nln_close close
typedef socklen_t nln_socklen;
#endif

struct nln_udp { nln_handle descriptor; };
static int nln_address(const char *host, uint16_t port, struct sockaddr_in *address) {
    memset(address, 0, sizeof *address);
    address->sin_family = AF_INET;
    #ifdef __APPLE__
    address->sin_len = sizeof *address;
    #endif
    address->sin_port = htons(port);
    return inet_pton(AF_INET, host, &address->sin_addr) == 1;
}
nln_udp *nln_udp_open(const char *local, const char *peer, uint16_t port) {
#ifdef _WIN32
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return NULL;
#endif
    nln_udp *result = calloc(1, sizeof *result);
    if (!result) {
        #ifdef _WIN32
        WSACleanup();
        #endif
        return NULL;
    }
    result->descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (result->descriptor == NLN_BAD) {
        free(result);
        #ifdef _WIN32
        WSACleanup();
        #endif
        return NULL;
    }
    struct sockaddr_in address;
    if (local && (!nln_address(local, 0, &address) || bind(result->descriptor, (struct sockaddr *)&address, sizeof address) != 0)) goto failed;
    if (peer && (!nln_address(peer, port, &address) || connect(result->descriptor, (struct sockaddr *)&address, sizeof address) != 0)) goto failed;
    return result;
failed:
    nln_udp_close(result);
    return NULL;
}
void nln_udp_close(nln_udp *socket) {
    if (socket) {
        nln_close(socket->descriptor); free(socket);
        #ifdef _WIN32
        WSACleanup();
        #endif
    }
}
int nln_udp_send(nln_udp *socket, const void *bytes, size_t count, const char *host, uint16_t port) {
    if (!socket || count > 65535) return -1;
    if (!host) return (int)send(socket->descriptor, (const char *)bytes, (int)count, 0);
    struct sockaddr_in address;
    if (!nln_address(host, port, &address)) return -1;
    return (int)sendto(socket->descriptor, (const char *)bytes, (int)count, 0, (struct sockaddr *)&address, sizeof address);
}
ptrdiff_t nln_udp_receive(nln_udp *socket, void *bytes, size_t capacity, int timeout_ms) {
    if (!socket || capacity > 65535 || timeout_ms < 0) return -1;
    #ifdef _WIN32
    WSAPOLLFD waiting = { socket->descriptor, POLLRDNORM, 0 };
    if (WSAPoll(&waiting, 1, timeout_ms) <= 0) return -1;
    #else
    struct pollfd waiting = { socket->descriptor, POLLIN, 0 };
    if (poll(&waiting, 1, timeout_ms) <= 0) return -1;
    #endif
    return recv(socket->descriptor, (char *)bytes, (int)capacity, 0);
}
int nln_udp_local(nln_udp *socket, char *address, size_t capacity) {
    struct sockaddr_in local;
    nln_socklen size = sizeof local;
    return socket && getsockname(socket->descriptor, (struct sockaddr *)&local, &size) == 0
        && inet_ntop(AF_INET, &local.sin_addr, address, (nln_socklen)capacity) != NULL;
}
int nln_windows_gateway(const char *local, char *address, size_t capacity) {
#ifdef _WIN32
    ULONG size = 16384, status = ERROR_BUFFER_OVERFLOW, index = 0;
    IP_ADAPTER_ADDRESSES *adapters = NULL;
    if (!local && GetBestInterface(inet_addr("1.1.1.1"), &index) != NO_ERROR) return 0;
    for (int retry = 0; retry < 3 && status == ERROR_BUFFER_OVERFLOW; ++retry) {
        free(adapters);
        adapters = malloc(size);
        if (!adapters) return 0;
        status = GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS, NULL, adapters, &size);
    }
    int found = 0;
    struct in_addr wanted;
    if (local && inet_pton(AF_INET, local, &wanted) != 1) goto finished;
    if (status != NO_ERROR) goto finished;
    for (IP_ADAPTER_ADDRESSES *adapter = adapters; adapter; adapter = adapter->Next) {
        int matches = !local && adapter->IfIndex == index;
        for (IP_ADAPTER_UNICAST_ADDRESS *entry = adapter->FirstUnicastAddress; local && entry; entry = entry->Next) {
            if (entry->Address.lpSockaddr->sa_family == AF_INET &&
                ((struct sockaddr_in *)entry->Address.lpSockaddr)->sin_addr.s_addr == wanted.s_addr) matches = 1;
        }
        if (!matches) continue;
        for (IP_ADAPTER_GATEWAY_ADDRESS_LH *entry = adapter->FirstGatewayAddress; entry; entry = entry->Next) {
            if (entry->Address.lpSockaddr->sa_family == AF_INET) {
                found = inet_ntop(AF_INET, &((struct sockaddr_in *)entry->Address.lpSockaddr)->sin_addr, address, (DWORD)capacity) != NULL;
                goto finished;
            }
        }
    }
finished:
    free(adapters);
    return found;
#else
    (void)local; (void)address; (void)capacity;
    return 0;
#endif
}
