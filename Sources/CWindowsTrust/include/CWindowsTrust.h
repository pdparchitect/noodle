// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Windows's Authenticode check, which the Windows SDK's Swift module map leaves out.
#ifndef C_WINDOWS_TRUST_H
#define C_WINDOWS_TRUST_H
#ifdef _WIN32

#include <stdint.h>

// Zero when the file at `path` carries an Authenticode signature whose chain Windows trusts and, unless
// `revocation` is zero, none of whose certificates is revoked; a revocation server that cannot be reached is not a
// revocation. Then the signer's
// certificate's common name and organization are written to `name` and `organization`, `capacity` characters each.
// Otherwise the status WinVerifyTrust reported.
int32_t trust_verify(const wchar_t *path, int32_t revocation, wchar_t *name, wchar_t *organization, uint32_t capacity);

#endif
#endif
