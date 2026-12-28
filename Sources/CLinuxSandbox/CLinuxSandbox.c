// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CLinuxSandbox.h"

#if defined(__linux__) && (defined(__aarch64__) || defined(__x86_64__))
#include <errno.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <string.h>
#include <sys/syscall.h>

#if defined(__aarch64__)
#define NATIVE_ARCHITECTURE AUDIT_ARCH_AARCH64
#else
#define NATIVE_ARCHITECTURE AUDIT_ARCH_X86_64
#endif

/// What a bot may not do, and the error it is told. These are the parts of the kernel that bring the most of its
/// bugs within reach of an ordinary process, and that no harness or the tools it runs need: io_uring,
/// userfaultfd, eBPF and perf events; keyrings; loading modules or another kernel; every way of mounting; swap,
/// rebooting and the kernel's log. Namespaces of its own are refused by bubblewrap.
static const struct { long number; int error; } refused[] = {
    // Said not to exist, so programs fall back to ordinary reads and writes.
    {SYS_io_uring_setup, ENOSYS}, {SYS_io_uring_enter, ENOSYS}, {SYS_io_uring_register, ENOSYS},
    {SYS_userfaultfd, EPERM}, {SYS_bpf, EPERM}, {SYS_perf_event_open, EPERM},
    {SYS_keyctl, EPERM}, {SYS_add_key, EPERM}, {SYS_request_key, EPERM},
    {SYS_init_module, EPERM}, {SYS_finit_module, EPERM}, {SYS_delete_module, EPERM},
    {SYS_kexec_load, EPERM}, {SYS_kexec_file_load, EPERM},
    {SYS_mount, EPERM}, {SYS_umount2, EPERM}, {SYS_pivot_root, EPERM}, {SYS_open_tree, EPERM},
    {SYS_move_mount, EPERM}, {SYS_fsopen, EPERM}, {SYS_fsconfig, EPERM}, {SYS_fsmount, EPERM},
    {SYS_fspick, EPERM}, {SYS_mount_setattr, EPERM},
    {SYS_swapon, EPERM}, {SYS_swapoff, EPERM}, {SYS_reboot, EPERM}, {SYS_acct, EPERM}, {SYS_syslog, EPERM},
#ifdef SYS_uselib
    {SYS_uselib, EPERM},
#endif
};

long noodle_bot_syscall_filter(void *buffer, size_t capacity) {
    struct sock_filter program[8 + 2 * sizeof refused / sizeof refused[0]];
    size_t count = 0;
    // Another architecture numbers its system calls differently, so a filter for this one would let them through:
    // a 32-bit program's are all refused.
    program[count++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch));
    program[count++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, NATIVE_ARCHITECTURE, 1, 0);
    program[count++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);
    program[count++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr));
#if defined(__x86_64__)
    // x32 shares x86_64's architecture and marks its numbers instead.
    program[count++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JGE | BPF_K, __X32_SYSCALL_BIT, 0, 1);
    program[count++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);
#endif
    for (size_t i = 0; i < sizeof refused / sizeof refused[0]; i++) {
        program[count++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, (uint32_t)refused[i].number, 0, 1);
        program[count++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | (uint32_t)refused[i].error);
    }
    program[count++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW);
    size_t size = count * sizeof program[0];
    if (size > capacity) return -1;
    memcpy(buffer, program, size);
    return (long)size;
}

long noodle_syscall_number(const char *name) {
    static const struct { const char *name; long number; } known[] = {
        {"read", SYS_read}, {"write", SYS_write}, {"openat", SYS_openat}, {"execve", SYS_execve},
        {"clone3", SYS_clone3}, {"getpid", SYS_getpid}, {"mmap", SYS_mmap}, {"socket", SYS_socket},
        {"io_uring_setup", SYS_io_uring_setup}, {"userfaultfd", SYS_userfaultfd}, {"bpf", SYS_bpf},
        {"perf_event_open", SYS_perf_event_open}, {"keyctl", SYS_keyctl}, {"add_key", SYS_add_key},
        {"init_module", SYS_init_module}, {"kexec_load", SYS_kexec_load}, {"mount", SYS_mount},
        {"fsopen", SYS_fsopen}, {"open_tree", SYS_open_tree}, {"mount_setattr", SYS_mount_setattr},
    };
    for (size_t i = 0; i < sizeof known / sizeof known[0]; i++) {
        if (strcmp(known[i].name, name) == 0) return known[i].number;
    }
    return -1;
}

uint32_t noodle_syscall_architecture(void) { return NATIVE_ARCHITECTURE; }

#else

long noodle_bot_syscall_filter(void *buffer, size_t capacity) { (void)buffer; (void)capacity; return -1; }
long noodle_syscall_number(const char *name) { (void)name; return -1; }
uint32_t noodle_syscall_architecture(void) { return 0; }

#endif
