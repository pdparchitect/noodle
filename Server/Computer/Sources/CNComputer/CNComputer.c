// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CNComputer.h"
#include <errno.h>
#include <fcntl.h>
#include <linux/capability.h>
#include <linux/if.h>
#include <linux/if_tun.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

// prctl is variadic, which Swift cannot call. A capability is raised into the ambient set only when it is in the
// inheritable set too, which capabilities set on a program do not put it in; a process may add one it holds.
int ncomputer_raise_ambient(int capability) {
    struct __user_cap_header_struct header = { _LINUX_CAPABILITY_VERSION_3, 0 };
    struct __user_cap_data_struct data[2];
    if (syscall(SYS_capget, &header, data) != 0) return -1;
    data[capability / 32].inheritable |= 1u << (capability % 32);
    if (syscall(SYS_capset, &header, data) != 0) return -1;
    return prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_RAISE, capability, 0, 0);
}

// A TAP only one open file may hold, unless it is persistent and let go of: Containerization's own TAPDevice keeps
// its file open, so Cloud Hypervisor's open by name fails as busy.
// TODO: Remove with ContainerNetwork's TAPs once Containerization persists its own (#398).
static int tap_persist(const char *name, int persist) {
    if (name == NULL || strlen(name) == 0 || strlen(name) >= IFNAMSIZ) return -EINVAL;
    int fd = open("/dev/net/tun", O_RDWR | O_CLOEXEC);
    if (fd < 0) return -errno;
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    ifr.ifr_flags = IFF_TAP | IFF_NO_PI;
    strncpy(ifr.ifr_name, name, IFNAMSIZ - 1);
    int result = 0;
    if (ioctl(fd, TUNSETIFF, &ifr) < 0 || ioctl(fd, TUNSETPERSIST, persist) < 0) result = -errno;
    close(fd);
    return result;
}

int ncomputer_tap_create(const char *name) { return tap_persist(name, 1); }

int ncomputer_tap_delete(const char *name) { return tap_persist(name, 0); }
