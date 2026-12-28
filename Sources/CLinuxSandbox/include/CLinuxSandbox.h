// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CLINUXSANDBOX_H
#define CLINUXSANDBOX_H

#include <stdint.h>
#include <stddef.h>

/// The system call filter bots run under, as the classic BPF program bubblewrap's --seccomp reads: written to
/// `buffer`, answering its size in bytes, or -1 when it does not fit or this is not Linux on arm64 or x86_64.
long noodle_bot_syscall_filter(void *buffer, size_t capacity);

/// This processor's number for the system call called `name`, or -1 when it has none; for tests.
long noodle_syscall_number(const char *name);

/// The architecture a system call filter sees for this processor's own system calls; 0 when not Linux.
uint32_t noodle_syscall_architecture(void);

#endif
