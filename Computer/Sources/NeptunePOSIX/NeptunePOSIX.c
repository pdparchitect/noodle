// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "NeptunePOSIX.h"
#include <sys/mman.h>
int noodle_neptune_shm_open(const char *name, int flags) {
    return shm_open(name, flags, 0600);
}
