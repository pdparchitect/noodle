// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CNCOMPUTER_H
#define CNCOMPUTER_H

/// Adds `capability`, which the process holds already, to its ambient set, so programs it starts hold it too.
/// Returns 0, or -1 with errno set.
int ncomputer_raise_ambient(int capability);

/// Makes the TAP device `name`, kept after this process lets go of it, so another program can open it by name, as
/// Cloud Hypervisor does. Returns 0, or -errno.
int ncomputer_tap_create(const char *name);

/// Removes the TAP device `name` that ncomputer_tap_create made. Returns 0, or -errno.
int ncomputer_tap_delete(const char *name);

#endif
