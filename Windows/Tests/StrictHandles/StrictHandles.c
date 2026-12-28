// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Strict handle checks for the Windows tests. As the test process starts, Windows is told to raise STATUS_INVALID_HANDLE
// wherever the process uses a handle that is not open, and to trace its handles: with the trace on, a close of a handle
// that is not open raises too, and a closed handle's number is not given out again at once. So a handle closed twice
// fails where the second close happens, instead of closing whatever Windows had given that number to meanwhile, which
// fails later somewhere else, if at all. Each hit is written with its stack to NOODLE_STRICT_HANDLES_LOG (standard
// error without it) and the first few as minidumps into NOODLE_STRICT_HANDLES_DUMPS when set. The test carries on, as
// Windows itself makes one such use now and then, in a thread that ends after the console test let go of the process's
// console; NOODLE_STRICT_HANDLES_CRASH=1 ends it at a hit instead. NOODLE_STRICT_HANDLES=0 turns the checks off.
#include <windows.h>
#include <dbghelp.h>
#include <stdio.h>
#include <string.h>
#include "StrictHandles.h"

#ifndef STATUS_HANDLE_NOT_CLOSABLE
#define STATUS_HANDLE_NOT_CLOSABLE ((DWORD)0xC0000235L)
#endif

static int state;
static volatile LONG hits;
static CRITICAL_SECTION lock;
static BOOL symbolsLoaded;
static __declspec(thread) int handling;

int noodle_strict_handles_state(void) { return state; }

static BOOL environmentIs(const wchar_t *name, const wchar_t *value) {
    wchar_t text[16];
    DWORD length = GetEnvironmentVariableW(name, text, 16);
    return length > 0 && length < 16 && wcscmp(text, value) == 0;
}

static HANDLE openLog(BOOL *owned) {
    wchar_t path[MAX_PATH];
    DWORD length = GetEnvironmentVariableW(L"NOODLE_STRICT_HANDLES_LOG", path, MAX_PATH);
    *owned = FALSE;
    if (length == 0 || length >= MAX_PATH) return GetStdHandle(STD_ERROR_HANDLE);
    HANDLE file = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetStdHandle(STD_ERROR_HANDLE);
    *owned = TRUE;
    return file;
}

static void writeText(HANDLE file, const char *text) {
    DWORD written;
    if (file && file != INVALID_HANDLE_VALUE) WriteFile(file, text, (DWORD)strlen(text), &written, NULL);
}

static void writeDump(EXCEPTION_POINTERS *pointers, LONG number) {
    wchar_t folder[MAX_PATH], path[MAX_PATH + 64];
    DWORD length = GetEnvironmentVariableW(L"NOODLE_STRICT_HANDLES_DUMPS", folder, MAX_PATH);
    if (length == 0 || length >= MAX_PATH || number > 3) return;
    swprintf(path, MAX_PATH + 64, L"%ls\\strict-%lu-%ld.dmp", folder, GetCurrentProcessId(), number);
    HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return;
    MINIDUMP_EXCEPTION_INFORMATION exception = { GetCurrentThreadId(), pointers, FALSE };
    MiniDumpWriteDump(GetCurrentProcess(), GetCurrentProcessId(), file,
                      MiniDumpWithThreadInfo | MiniDumpWithHandleData | MiniDumpWithUnloadedModules |
                          MiniDumpWithIndirectlyReferencedMemory,
                      &exception, NULL, NULL);
    CloseHandle(file);
}

static void describeFrame(char *line, size_t size, int index, void *address) {
    HMODULE module = NULL;
    char moduleName[MAX_PATH] = "?";
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           (LPCSTR)address, &module)) {
        char path[MAX_PATH];
        if (GetModuleFileNameA(module, path, MAX_PATH)) {
            const char *slash = strrchr(path, '\\');
            strncpy_s(moduleName, MAX_PATH, slash ? slash + 1 : path, _TRUNCATE);
        }
    }
    char symbolText[sizeof(SYMBOL_INFO) + 512];
    SYMBOL_INFO *symbol = (SYMBOL_INFO *)symbolText;
    memset(symbolText, 0, sizeof symbolText);
    symbol->SizeOfStruct = sizeof(SYMBOL_INFO);
    symbol->MaxNameLen = 511;
    DWORD64 displacement = 0;
    const char *name = "";
    if (symbolsLoaded && SymFromAddr(GetCurrentProcess(), (DWORD64)address, &displacement, symbol)) name = symbol->Name;
    IMAGEHLP_LINE64 source = { sizeof(IMAGEHLP_LINE64) };
    DWORD column = 0;
    char where[400] = "";
    if (symbolsLoaded && SymGetLineFromAddr64(GetCurrentProcess(), (DWORD64)address, &column, &source))
        snprintf(where, sizeof where, " %s:%lu", source.FileName, source.LineNumber);
    snprintf(line, size, "  #%02d %p %s+0x%llx %s+0x%llx%s\r\n", index, address, moduleName,
             (unsigned long long)((char *)address - (char *)module), name, (unsigned long long)displacement, where);
}

static LONG CALLBACK onException(EXCEPTION_POINTERS *pointers) {
    EXCEPTION_RECORD *record = pointers->ExceptionRecord;
    // A close of a handle protected from closing, which Windows raises as the trace is on, is a stray close too.
    BOOL invalid = record->ExceptionCode == STATUS_INVALID_HANDLE || record->ExceptionCode == STATUS_HANDLE_NOT_CLOSABLE;
    if (!invalid || handling) return EXCEPTION_CONTINUE_SEARCH;
    handling = 1;
    LONG number = InterlockedIncrement(&hits);
    EnterCriticalSection(&lock);
    if (!symbolsLoaded) {
        SymSetOptions(SYMOPT_UNDNAME | SYMOPT_LOAD_LINES | SYMOPT_DEFERRED_LOADS | SYMOPT_FAIL_CRITICAL_ERRORS);
        symbolsLoaded = SymInitialize(GetCurrentProcess(), NULL, TRUE);
    } else {
        SymRefreshModuleList(GetCurrentProcess());
    }
    BOOL owned;
    HANDLE log = openLog(&owned);
    char line[1200];
    SYSTEMTIME now;
    GetLocalTime(&now);
    snprintf(line, sizeof line,
             "STRICTHANDLE hit %ld pid %lu thread %lu at %02d:%02d:%02d.%03d code 0x%08lx flags 0x%lx address %p",
             number, GetCurrentProcessId(), GetCurrentThreadId(), now.wHour, now.wMinute, now.wSecond,
             now.wMilliseconds, record->ExceptionCode, record->ExceptionFlags, record->ExceptionAddress);
    writeText(log, line);
    for (DWORD i = 0; i < record->NumberParameters && i < 4; i++) {
        snprintf(line, sizeof line, " p%lu=0x%llx", i, (unsigned long long)record->ExceptionInformation[i]);
        writeText(log, line);
    }
    writeText(log, "\r\n");
    void *frames[62];
    USHORT count = RtlCaptureStackBackTrace(0, 62, frames, NULL);
    for (USHORT i = 0; i < count; i++) {
        describeFrame(line, sizeof line, i, frames[i]);
        writeText(log, line);
    }
    writeText(log, "STRICTHANDLE end\r\n");
    if (owned) CloseHandle(log);
    writeDump(pointers, number);
    LeaveCriticalSection(&lock);
    handling = 0;
    if ((record->ExceptionFlags & EXCEPTION_NONCONTINUABLE) || environmentIs(L"NOODLE_STRICT_HANDLES_CRASH", L"1"))
        return EXCEPTION_CONTINUE_SEARCH;
    return EXCEPTION_CONTINUE_EXECUTION;
}

__attribute__((constructor)) static void startStrictHandles(void) {
    if (environmentIs(L"NOODLE_STRICT_HANDLES", L"0")) return;
    InitializeCriticalSection(&lock);
    AddVectoredExceptionHandler(1, onException);
    PROCESS_MITIGATION_STRICT_HANDLE_CHECK_POLICY policy = { 0 };
    policy.RaiseExceptionOnInvalidHandleReference = 1;
    policy.HandleExceptionsPermanentlyEnabled = 1;
    state = SetProcessMitigationPolicy(ProcessStrictHandleCheckPolicy, &policy, sizeof policy) ? 1 : -(int)GetLastError();
    // ProcessHandleTracing, with the most entries Windows keeps.
    typedef LONG (NTAPI *SetInformation)(HANDLE, ULONG, PVOID, ULONG);
    SetInformation set = (SetInformation)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtSetInformationProcess");
    ULONG tracing[2] = { 0, 0x20000 };
    if (state == 1 && (!set || set(GetCurrentProcess(), 32, tracing, sizeof tracing) != 0)) state = -1;
    BOOL owned;
    HANDLE log = openLog(&owned);
    if (owned) {
        char line[200];
        snprintf(line, sizeof line, "STRICTHANDLE start pid %lu state %d\r\n", GetCurrentProcessId(), state);
        writeText(log, line);
        CloseHandle(log);
    }
}
