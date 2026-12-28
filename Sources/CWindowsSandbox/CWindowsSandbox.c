// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifdef _WIN32
#include <windows.h>
#include <userenv.h>
#include <aclapi.h>
#include <sddl.h>
#include <stdlib.h>
#include <wchar.h>
#include "CWindowsSandbox.h"

static BOOL has_low_label(PACL sacl) {
    for (DWORD i = 0; sacl && i < sacl->AceCount; i++) {
        ACE_HEADER *header;
        if (!GetAce(sacl, i, (void **)&header) || header->AceType != SYSTEM_MANDATORY_LABEL_ACE_TYPE) continue;
        SYSTEM_MANDATORY_LABEL_ACE *label = (SYSTEM_MANDATORY_LABEL_ACE *)header;
        SID *level = (SID *)&label->SidStart;
        if (level->SubAuthority[0] == SECURITY_MANDATORY_LOW_RID && !(header->AceFlags & INHERITED_ACE)) return TRUE;
    }
    return FALSE;
}

uint32_t sandbox_writable(const wchar_t *path) {
    PACL sacl = NULL;
    PSECURITY_DESCRIPTOR labels = NULL;
    DWORD result = GetNamedSecurityInfoW(path, SE_FILE_OBJECT, LABEL_SECURITY_INFORMATION, NULL, NULL, NULL, &sacl, &labels);
    // Labelled before: labelling again would pass it down the folder's whole tree, slowly.
    if (result == ERROR_SUCCESS && !has_low_label(sacl)) {
        PSECURITY_DESCRIPTOR low = NULL;
        PACL lowSacl = NULL;
        BOOL present = FALSE, defaulted = FALSE;
        if (ConvertStringSecurityDescriptorToSecurityDescriptorW(L"S:(ML;OICI;NW;;;LW)", SDDL_REVISION_1, &low, NULL)
            && GetSecurityDescriptorSacl(low, &present, &lowSacl, &defaulted)) {
            result = SetNamedSecurityInfoW((LPWSTR)path, SE_FILE_OBJECT, LABEL_SECURITY_INFORMATION, NULL, NULL, NULL, lowSacl);
        } else {
            result = GetLastError();
        }
        LocalFree(low);
    }
    LocalFree(labels);
    return result;
}

// The window station and desktop bots start on, made once and kept for as long as the server runs. A program
// that loads user32, as most do, needs one it may use; the server's own may not admit a restricted, low-integrity
// process, as under a service or SSH, and the person's desktop is no place for a bot.
static INIT_ONCE desktop_once = INIT_ONCE_STATIC_INIT;
static HWINSTA bots_station;
static HDESK bots_desktop;
static wchar_t bots_desktop_path[256];

static BOOL CALLBACK make_desktop(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once; (void)parameter; (void)context;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;;GA;;;WD)S:(ML;;NW;;;LW)", SDDL_REVISION_1, &descriptor, NULL)) {
        return FALSE;
    }
    SECURITY_ATTRIBUTES attributes = { sizeof(attributes), descriptor, FALSE };
    HWINSTA own = GetProcessWindowStation();
    // Windows only lets administrators supply a name. Use the logon session's generated name.
    HWINSTA station = own ? CreateWindowStationW(NULL, 0, WINSTA_ALL_ACCESS, &attributes) : NULL;
    wchar_t station_name[128];
    wchar_t desktop_name[32];
    USEROBJECTFLAGS station_flags;
    DWORD bytes_needed;
    DWORD error = ERROR_SUCCESS;
    if (!station ||
        !GetUserObjectInformationW(station, UOI_NAME, station_name, sizeof(station_name), &bytes_needed) ||
        !GetUserObjectInformationW(station, UOI_FLAGS, &station_flags, sizeof(station_flags), &bytes_needed)) {
        error = GetLastError();
    } else if (station_flags.dwFlags & WSF_VISIBLE) {
        error = ERROR_ACCESS_DENIED;
    } else {
        // Windows can reuse the logon session's station. Isolate each server's bots on its own desktop.
        swprintf(desktop_name, ARRAYSIZE(desktop_name), L"Bots-%lu", GetCurrentProcessId());
        swprintf(bots_desktop_path, ARRAYSIZE(bots_desktop_path), L"%ls\\%ls", station_name, desktop_name);
        if (!SetProcessWindowStation(station)) {
            error = GetLastError();
        } else {
            bots_desktop = CreateDesktopW(desktop_name, NULL, NULL, 0, GENERIC_ALL, &attributes);
            if (!bots_desktop) error = GetLastError();
            if (!SetProcessWindowStation(own) && error == ERROR_SUCCESS) error = GetLastError();
        }
    }
    LocalFree(descriptor);
    if (!station || !bots_desktop || error != ERROR_SUCCESS) {
        if (bots_desktop) CloseDesktop(bots_desktop);
        bots_desktop = NULL;
        if (station) CloseWindowStation(station);
        SetLastError(error ? error : ERROR_GEN_FAILURE);
        return FALSE;
    }
    bots_station = station;
    return TRUE;
}

// The server's token, restricted for a bot: Administrators for denying only, no privileges but passing through
// folders, and low integrity, so it writes only where a folder is labelled low. It still reads what the account can.
static DWORD bot_token(HANDLE *token) {
    HANDLE own;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ASSIGN_PRIMARY | TOKEN_ADJUST_DEFAULT, &own)) {
        return GetLastError();
    }
    BYTE administrators[SECURITY_MAX_SID_SIZE], localAdministrator[SECURITY_MAX_SID_SIZE], low[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof(administrators); CreateWellKnownSid(WinBuiltinAdministratorsSid, NULL, administrators, &size);
    size = sizeof(localAdministrator); CreateWellKnownSid(WinLocalAccountAndAdministratorSid, NULL, localAdministrator, &size);
    size = sizeof(low); CreateWellKnownSid(WinLowLabelSid, NULL, low, &size);
    SID_AND_ATTRIBUTES denied[] = { { (PSID)administrators, 0 }, { (PSID)localAdministrator, 0 } };
    DWORD error = 0;
    if (!CreateRestrictedToken(own, DISABLE_MAX_PRIVILEGE, 2, denied, 0, NULL, 0, NULL, token)) {
        error = GetLastError();
    } else {
        TOKEN_MANDATORY_LABEL label = { { (PSID)low, SE_GROUP_INTEGRITY } };
        if (!SetTokenInformation(*token, TokenIntegrityLevel, &label, sizeof(label) + GetLengthSid((PSID)low))) {
            error = GetLastError();
            CloseHandle(*token);
        }
    }
    CloseHandle(own);
    return error;
}

// Reads and drops what a bot's console draws, which nobody watches, so it never stops for want of a reader.
static DWORD WINAPI drain_console(LPVOID pipe) {
    char buffer[4096];
    DWORD read;
    while (ReadFile((HANDLE)pipe, buffer, sizeof(buffer), &read, NULL) && read > 0) {}
    CloseHandle((HANDLE)pipe);
    return 0;
}

// A console of the bot's own, run by Windows under the server's account. Without one, each console program the
// bot started would get a new console run as the bot, which a restricted, low-integrity process cannot start;
// and sharing the server's would let a bot send it Control-C.
static HRESULT make_console(HPCON *console, HANDLE *consoleInput) {
    HANDLE inputRead, inputWrite, outputRead, outputWrite;
    if (!CreatePipe(&inputRead, &inputWrite, NULL, 0)) return HRESULT_FROM_WIN32(GetLastError());
    if (!CreatePipe(&outputRead, &outputWrite, NULL, 0)) {
        DWORD error = GetLastError();
        CloseHandle(inputRead);
        CloseHandle(inputWrite);
        return HRESULT_FROM_WIN32(error);
    }
    COORD size = { 120, 40 };
    HRESULT result = CreatePseudoConsole(size, inputRead, outputWrite, 0, console);
    // The console keeps its own copies. Nothing is typed into it, but it ends everything in it once its input
    // closes, so the server holds that open until the bot ends.
    CloseHandle(inputRead);
    CloseHandle(outputWrite);
    if (SUCCEEDED(result)) *consoleInput = inputWrite; else CloseHandle(inputWrite);
    HANDLE drainer = SUCCEEDED(result) ? CreateThread(NULL, 0, drain_console, outputRead, 0, NULL) : NULL;
    if (drainer) CloseHandle(drainer); else CloseHandle(outputRead);
    return result;
}

void sandbox_close_console(void *console, void *consoleInput) {
    if (console) ClosePseudoConsole((HPCON)console);
    if (consoleInput) CloseHandle(consoleInput);
}

// One end of a pipe for the child and the other for the server. Neither may be inherited yet: Swift's Foundation
// starts each process inheriting every handle that may be, so one it started meanwhile would hold the bot's output
// open after the bot ended.
static BOOL make_pipe(HANDLE *childEnd, HANDLE *serverEnd, BOOL childReads) {
    HANDLE read, write;
    if (!CreatePipe(&read, &write, NULL, 0)) return FALSE;
    *childEnd = childReads ? read : write;
    *serverEnd = childReads ? write : read;
    return TRUE;
}

uint32_t sandbox_spawn(const wchar_t *application, wchar_t *commandLine, wchar_t *environment,
                       const wchar_t *directory, struct sandbox_child *child) {
    DWORD error = 0;
    HANDLE childInput = NULL, childOutput = NULL, childErrors = NULL;
    HANDLE input = NULL, output = NULL, errors = NULL, job = NULL, token = NULL;
    HPCON console = NULL;
    HANDLE consoleInput = NULL;
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = NULL;

    if ((error = bot_token(&token)) != 0) { token = NULL; goto done; }
    if (!make_pipe(&childInput, &input, TRUE) || !make_pipe(&childOutput, &output, FALSE)
        || !make_pipe(&childErrors, &errors, FALSE)) { error = GetLastError(); goto done; }

    job = CreateJobObjectW(NULL, NULL);
    if (!job) { error = GetLastError(); goto done; }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = { 0 };
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits))) { error = GetLastError(); goto done; }

    HRESULT made = make_console(&console, &consoleInput);
    if (FAILED(made)) { console = NULL; error = HRESULT_CODE(made); goto done; }
    SIZE_T listSize = 0;
    InitializeProcThreadAttributeList(NULL, 3, 0, &listSize);
    attributes = malloc(listSize);
    if (!attributes || !InitializeProcThreadAttributeList(attributes, 3, 0, &listSize)) { error = ERROR_NOT_ENOUGH_MEMORY; goto done; }
    HANDLE inherited[] = { childInput, childOutput, childErrors };
    if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited, sizeof(inherited), NULL, NULL)
        || !UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST, &job, sizeof(job), NULL, NULL)
        || !UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, sizeof(console), NULL, NULL)) {
        error = GetLastError();
        goto done;
    }

    if (!InitOnceExecuteOnce(&desktop_once, make_desktop, NULL, NULL)) { error = GetLastError(); goto done; }
    STARTUPINFOEXW startup = { 0 };
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.lpDesktop = bots_desktop_path;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = childInput;
    startup.StartupInfo.hStdOutput = childOutput;
    startup.StartupInfo.hStdError = childErrors;
    startup.lpAttributeList = attributes;
    PROCESS_INFORMATION process = { 0 };
    // The handle list takes only handles that may be inherited, so the child's ends may be just for its start, and
    // are closed right after it.
    for (int i = 0; i < 3; i++) SetHandleInformation(inherited[i], HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    if (!CreateProcessAsUserW(token, application, commandLine, NULL, NULL, TRUE,
                              EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                              environment, directory, &startup.StartupInfo, &process)) {
        error = GetLastError();
        goto done;
    }
    CloseHandle(process.hThread);
    child->input = input;
    child->output = output;
    child->errors = errors;
    child->process = process.hProcess;
    child->job = job;
    child->console = console;
    child->consoleInput = consoleInput;
    child->identifier = process.dwProcessId;
    input = output = errors = job = NULL;
    console = NULL;
    consoleInput = NULL;

done:
    if (attributes) { DeleteProcThreadAttributeList(attributes); free(attributes); }
    // The child has its own copies now, and the server must not keep them, or the pipes never end.
    if (childInput) CloseHandle(childInput);
    if (childOutput) CloseHandle(childOutput);
    if (childErrors) CloseHandle(childErrors);
    if (input) CloseHandle(input);
    if (output) CloseHandle(output);
    if (errors) CloseHandle(errors);
    if (job) CloseHandle(job);
    if (token) CloseHandle(token);
    if (console) ClosePseudoConsole(console);
    if (consoleInput) CloseHandle(consoleInput);
    return error;
}

uint32_t sandbox_wait_empty(void *job, uint32_t milliseconds) {
    ULONGLONG deadline = GetTickCount64() + milliseconds;
    for (;;) {
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION accounting;
        if (!QueryInformationJobObject(job, JobObjectBasicAccountingInformation, &accounting, sizeof(accounting), NULL)
            || accounting.ActiveProcesses == 0) return 1;
        if (GetTickCount64() >= deadline) return 0;
        Sleep(10);
    }
}

void *sandbox_reading_thread(void) {
    return OpenThread(THREAD_TERMINATE, FALSE, GetCurrentThreadId());
}

void sandbox_stop_reading(void *thread) { if (thread) CancelSynchronousIo(thread); }

uint32_t sandbox_wait(void *process) {
    WaitForSingleObject(process, INFINITE);
    DWORD code = 1;
    GetExitCodeProcess(process, &code);
    return code;
}

void sandbox_end(void *job, uint32_t code) { if (job) TerminateJobObject(job, code); }

void sandbox_close(void *handle) { if (handle) CloseHandle(handle); }

long long sandbox_read(void *handle, void *buffer, uint32_t count) {
    DWORD read = 0;
    if (ReadFile(handle, buffer, count, &read, NULL)) return read;
    return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
}

long long sandbox_write(void *handle, const void *buffer, uint32_t count) {
    DWORD written = 0;
    return WriteFile(handle, buffer, count, &written, NULL) ? written : -1;
}
#endif
