// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifdef _WIN32
#include <windows.h>
#include <wincrypt.h>
#include <wintrust.h>
#include <softpub.h>
#include "CWindowsTrust.h"

static LONG verify(const wchar_t *path, DWORD revocation, wchar_t *name, wchar_t *organization, uint32_t capacity) {
    WINTRUST_FILE_INFO file = { sizeof file };
    file.pcwszFilePath = path;
    WINTRUST_DATA data = { sizeof data };
    data.dwUIChoice = WTD_UI_NONE;
    data.fdwRevocationChecks = revocation;
    data.dwUnionChoice = WTD_CHOICE_FILE;
    data.pFile = &file;
    data.dwStateAction = WTD_STATEACTION_VERIFY;
    data.dwProvFlags = revocation == WTD_REVOKE_NONE ? 0 : WTD_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT;
    GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
    LONG status = WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &data);
    if (status == ERROR_SUCCESS) {
        CRYPT_PROVIDER_DATA *provider = WTHelperProvDataFromStateData(data.hWVTStateData);
        CRYPT_PROVIDER_SGNR *signer = provider ? WTHelperGetProvSignerFromChain(provider, 0, FALSE, 0) : NULL;
        CRYPT_PROVIDER_CERT *leaf = signer ? WTHelperGetProvCertFromChain(signer, 0) : NULL;
        if (leaf && leaf->pCert) {
            CertGetNameStringW(leaf->pCert, CERT_NAME_ATTR_TYPE, 0, szOID_COMMON_NAME, name, capacity);
            CertGetNameStringW(leaf->pCert, CERT_NAME_ATTR_TYPE, 0, szOID_ORGANIZATION_NAME, organization, capacity);
        } else {
            status = TRUST_E_NOSIGNATURE;
        }
    }
    data.dwStateAction = WTD_STATEACTION_CLOSE;
    WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &data);
    return status;
}

int32_t trust_verify(const wchar_t *path, int32_t revocation, wchar_t *name, wchar_t *organization, uint32_t capacity) {
    if (capacity) { name[0] = 0; organization[0] = 0; }
    LONG status = verify(path, revocation ? WTD_REVOKE_WHOLECHAIN : WTD_REVOKE_NONE, name, organization, capacity);
    // Offline, revocation cannot be checked; a certificate known to be revoked still fails above.
    if (status == CERT_E_REVOCATION_FAILURE) status = verify(path, WTD_REVOKE_NONE, name, organization, capacity);
    return (int32_t)status;
}
#endif
