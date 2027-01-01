// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#define NOMINMAX
#include <windows.h>
#include <shlwapi.h>
#include <wrl.h>
#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>
#include <cwchar>
#include <memory>
#include <string>
#include <unordered_map>
#include <utility>
#include "NoodletPlayer.h"

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;

namespace {
constexpr wchar_t windowClass[] = L"Noodle.NoodletPlayer";
constexpr UINT failed = WM_APP + 1;

std::wstring wide(const char *text) {
    if (!text) return {};
    int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, nullptr, 0);
    if (size <= 1) return {};
    std::wstring result(size, 0);
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, result.data(), size);
    result.pop_back();
    return result;
}

struct WebText {
    LPWSTR value = nullptr;
    ~WebText() { CoTaskMemFree(value); }

    std::string utf8() const {
        if (!value) return {};
        int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, -1, nullptr, 0, nullptr, nullptr);
        if (size <= 1) return {};
        std::string result(size, 0);
        WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, -1, result.data(), size, nullptr, nullptr);
        result.pop_back();
        return result;
    }
};

// WebView2 configuration can override the supplied user data directory. Check the
// directory identity before creating a controller, including when its spelling differs.
bool directoryInfo(const wchar_t *folder, BY_HANDLE_FILE_INFORMATION &info) {
    HANDLE handle = CreateFileW(folder, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (handle == INVALID_HANDLE_VALUE) return false;
    bool valid = GetFileInformationByHandle(handle, &info) &&
                 (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
    CloseHandle(handle);
    return valid;
}

struct Pending {
    ComPtr<ICoreWebView2Deferral> deferral;
    ComPtr<ICoreWebView2WebResourceRequestedEventArgs> resource;
    ComPtr<ICoreWebView2PermissionRequestedEventArgs> camera;
};

struct Player : std::enable_shared_from_this<Player> {
    uint64_t id, next = 0;
    HWND hwnd = nullptr;
    PlayerEvent notify;
    std::wstring entry, origin, script;
    ComPtr<ICoreWebView2Environment> environment;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2_27> web;
    ComPtr<ICoreWebView2WebResourceResponse> denied;
    std::unordered_map<uint64_t, Pending> pending;
    bool started = false;
    UINT64 navigation = 0;
    const char *error = nullptr;

    void fail(const char *message) {
        if (!hwnd || error) return;
        error = message;
        PostMessageW(hwnd, failed, 0, 0);
    }

    void resize() {
        RECT bounds;
        if (controller && GetClientRect(hwnd, &bounds)) controller->put_Bounds(bounds);
    }

    bool onEntry() const {
        WebText url;
        return hwnd && !error && web && SUCCEEDED(web->get_Source(&url.value)) && url.value && entry == url.value;
    }

    void resource(ICoreWebView2WebResourceRequestedEventArgs *args) {
        // Leave an explicit denial in place until Swift supplies bytes. Completing the
        // deferral without a response would send the original request to the network.
        if (FAILED(args->put_Response(denied.Get()))) {
            fail("Could not isolate noodlet requests.");
            return;
        }
        ComPtr<ICoreWebView2WebResourceRequest> request;
        WebText method, url;
        COREWEBVIEW2_WEB_RESOURCE_CONTEXT context;
        if (!hwnd || error || FAILED(args->get_Request(&request)) || !request ||
            FAILED(request->get_Method(&method.value)) || !method.value || wcscmp(method.value, L"GET") ||
            FAILED(request->get_Uri(&url.value)) || !url.value || wcsncmp(url.value, L"https://", 8) ||
            FAILED(args->get_ResourceContext(&context)) ||
            (context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT && entry != url.value)) return;
        Pending item;
        item.resource = args;
        if (FAILED(args->GetDeferral(&item.deferral)) || !item.deferral) return;
        auto key = ++next;
        pending.emplace(key, std::move(item));
        notify(id, "resource", key, url.utf8().c_str());
    }

    void permission(ICoreWebView2PermissionRequestedEventArgs *args) {
        ComPtr<ICoreWebView2PermissionRequestedEventArgs3> options;
        if (FAILED(args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY)) ||
            FAILED(args->QueryInterface(IID_PPV_ARGS(&options))) || FAILED(options->put_SavesInProfile(FALSE))) {
            fail("Could not isolate noodlet permissions.");
            return;
        }
        COREWEBVIEW2_PERMISSION_KIND kind;
        WebText url;
        if (!onEntry() || FAILED(args->get_PermissionKind(&kind)) || kind != COREWEBVIEW2_PERMISSION_KIND_CAMERA ||
            FAILED(args->get_Uri(&url.value)) || !url.value) return;
        std::wstring uri(url.value);
        if (uri != entry && uri != origin && uri != origin + L"/") return;
        Pending item;
        item.camera = args;
        if (FAILED(args->GetDeferral(&item.deferral)) || !item.deferral) return;
        auto key = ++next;
        pending.emplace(key, std::move(item));
        notify(id, "camera", key, url.utf8().c_str());
    }

    bool configure() {
        ComPtr<ICoreWebView2Controller4> drop;
        ComPtr<ICoreWebView2> view;
        ComPtr<ICoreWebView2Settings> basic;
        ComPtr<ICoreWebView2Settings8> settings;
        if (FAILED(controller.As(&drop)) || FAILED(drop->put_AllowExternalDrop(FALSE)) ||
            FAILED(controller->get_CoreWebView2(&view)) || FAILED(view.As(&web)) ||
            FAILED(web->get_Settings(&basic)) || FAILED(basic.As(&settings)) ||
            FAILED(settings->put_AreDevToolsEnabled(FALSE)) ||
            FAILED(settings->put_AreDefaultContextMenusEnabled(FALSE)) ||
            FAILED(settings->put_AreBrowserAcceleratorKeysEnabled(FALSE)) ||
            FAILED(settings->put_AreDefaultScriptDialogsEnabled(FALSE)) ||
            FAILED(settings->put_AreHostObjectsAllowed(FALSE)) ||
            FAILED(settings->put_IsBuiltInErrorPageEnabled(FALSE)) ||
            FAILED(settings->put_IsPasswordAutosaveEnabled(FALSE)) ||
            FAILED(settings->put_IsGeneralAutofillEnabled(FALSE)) ||
            FAILED(settings->put_IsSwipeNavigationEnabled(FALSE)) ||
            FAILED(settings->put_IsStatusBarEnabled(FALSE)) ||
            FAILED(settings->put_IsWebMessageEnabled(TRUE))) return false;

        auto weak = weak_from_this();
        EventRegistrationToken token{};
        if (FAILED(environment->CreateWebResourceResponse(nullptr, 403, L"Forbidden", L"Cache-Control: no-store", &denied)) ||
            FAILED(web->AddWebResourceRequestedFilterWithRequestSourceKinds(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
                COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_ALL)) ||
            FAILED(web->add_WebResourceRequested(Callback<ICoreWebView2WebResourceRequestedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *args) -> HRESULT {
                    if (auto self = weak.lock()) self->resource(args);
                    return S_OK;
                }).Get(), &token))) return false;

        if (FAILED(web->add_NavigationStarting(Callback<ICoreWebView2NavigationStartingEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) -> HRESULT {
                    auto self = weak.lock();
                    WebText url;
                    if (!self || self->started || self->error || FAILED(args->get_Uri(&url.value)) ||
                        !url.value || self->entry != url.value || FAILED(args->get_NavigationId(&self->navigation)))
                        return args->put_Cancel(TRUE);
                    self->started = true;
                    return S_OK;
                }).Get(), &token)) ||
            FAILED(web->add_NavigationCompleted(Callback<ICoreWebView2NavigationCompletedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *args) -> HRESULT {
                    auto self = weak.lock();
                    UINT64 navigation;
                    if (!self || !self->started || FAILED(args->get_NavigationId(&navigation)) ||
                        navigation != self->navigation) return S_OK;
                    BOOL success;
                    int status;
                    ComPtr<ICoreWebView2NavigationCompletedEventArgs2> response;
                    if (FAILED(args->get_IsSuccess(&success)) || !success ||
                        FAILED(args->QueryInterface(IID_PPV_ARGS(&response))) ||
                        FAILED(response->get_HttpStatusCode(&status)) || status != 200)
                        self->fail("Could not load the noodlet's start page.");
                    return S_OK;
                }).Get(), &token)) ||
            FAILED(web->add_FrameNavigationStarting(Callback<ICoreWebView2NavigationStartingEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) { return args->put_Cancel(TRUE); }
                ).Get(), &token)) ||
            FAILED(web->add_NewWindowRequested(Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *args) { return args->put_Handled(TRUE); }
                ).Get(), &token)) ||
            FAILED(web->add_LaunchingExternalUriScheme(Callback<ICoreWebView2LaunchingExternalUriSchemeEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2LaunchingExternalUriSchemeEventArgs *args) { return args->put_Cancel(TRUE); }
                ).Get(), &token)) ||
            FAILED(web->add_DownloadStarting(Callback<ICoreWebView2DownloadStartingEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *args) { return args->put_Cancel(TRUE); }
                ).Get(), &token)) ||
            FAILED(web->add_ScreenCaptureStarting(Callback<ICoreWebView2ScreenCaptureStartingEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2ScreenCaptureStartingEventArgs *args) { return args->put_Cancel(TRUE); }
                ).Get(), &token))) return false;

        if (FAILED(web->add_PermissionRequested(Callback<ICoreWebView2PermissionRequestedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2PermissionRequestedEventArgs *args) -> HRESULT {
                    if (auto self = weak.lock()) self->permission(args);
                    else args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
                    return S_OK;
                }).Get(), &token)) ||
            FAILED(web->add_WebMessageReceived(Callback<ICoreWebView2WebMessageReceivedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2WebMessageReceivedEventArgs *args) -> HRESULT {
                    auto self = weak.lock();
                    WebText source, text;
                    if (self && self->onEntry() && SUCCEEDED(args->get_Source(&source.value)) &&
                        source.value && self->entry == source.value &&
                        SUCCEEDED(args->TryGetWebMessageAsString(&text.value)) && text.value)
                        self->notify(self->id, "message", 0, text.utf8().c_str());
                    return S_OK;
                }).Get(), &token)) ||
            FAILED(web->add_ProcessFailed(Callback<ICoreWebView2ProcessFailedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *) -> HRESULT {
                    if (auto self = weak.lock()) self->fail("The noodlet player stopped.");
                    return S_OK;
                }).Get(), &token))) return false;

        resize();
        return SUCCEEDED(controller->put_IsVisible(TRUE)) &&
            SUCCEEDED(web->AddScriptToExecuteOnDocumentCreated(script.c_str(),
                Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>(
                    [weak](HRESULT result, LPCWSTR scriptID) -> HRESULT {
                        if (auto self = weak.lock(); self && self->hwnd && !self->error) {
                            if (FAILED(result) || !scriptID || FAILED(self->web->Navigate(self->entry.c_str())))
                                self->fail("Could not start the noodlet.");
                        }
                        return S_OK;
                    }).Get()));
    }

    bool start(const wchar_t *profile) {
        BY_HANDLE_FILE_INFORMATION expected;
        if ((!CreateDirectoryW(profile, nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) ||
            !directoryInfo(profile, expected) || !PathIsDirectoryEmptyW(profile)) return false;
        auto options = Make<CoreWebView2EnvironmentOptions>();
        // Synthetic responses need no sockets. Also block speculative traffic and Chromium's
        // implicit proxy bypass for loopback, which run outside the page's fetch API.
        if (!options || FAILED(options->put_ExclusiveUserDataFolderAccess(TRUE)) ||
            FAILED(options->put_AdditionalBrowserArguments(
                L"--disable-background-networking --dns-prefetch-disable --disable-quic "
                L"--host-resolver-rules=\"MAP * ~NOTFOUND\" --proxy-server=http://blocked.invalid:1 "
                L"--proxy-bypass-list=<-loopback> --force-webrtc-ip-handling-policy=disable_non_proxied_udp"))) return false;
        auto weak = weak_from_this();
        return SUCCEEDED(CreateCoreWebView2EnvironmentWithOptions(nullptr, profile, options.Get(),
            Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
                [weak, expected](HRESULT result, ICoreWebView2Environment *environment) -> HRESULT {
                    auto self = weak.lock();
                    if (!self || !self->hwnd) return S_OK;
                    if (FAILED(result) || !environment) {
                        self->fail("Could not start WebView2.");
                        return S_OK;
                    }
                    ComPtr<ICoreWebView2Environment7> profile;
                    WebText folder;
                    BY_HANDLE_FILE_INFORMATION actual;
                    if (FAILED(environment->QueryInterface(IID_PPV_ARGS(&profile))) ||
                        FAILED(profile->get_UserDataFolder(&folder.value)) || !folder.value ||
                        !directoryInfo(folder.value, actual) || actual.dwVolumeSerialNumber != expected.dwVolumeSerialNumber ||
                        actual.nFileIndexHigh != expected.nFileIndexHigh || actual.nFileIndexLow != expected.nFileIndexLow) {
                        self->fail("Could not isolate the noodlet's browser profile.");
                        return S_OK;
                    }
                    self->environment = environment;
                    HRESULT status = environment->CreateCoreWebView2Controller(self->hwnd,
                        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                            [weak](HRESULT result, ICoreWebView2Controller *controller) -> HRESULT {
                                auto self = weak.lock();
                                if (!self || !self->hwnd) {
                                    if (controller) controller->Close();
                                    return S_OK;
                                }
                                self->controller = controller;
                                if (FAILED(result) || !controller || !self->configure())
                                    self->fail("Could not prepare the noodlet player. Update WebView2 and try again.");
                                return S_OK;
                            }).Get());
                    if (FAILED(status)) self->fail("Could not create a WebView2 window.");
                    return S_OK;
                }).Get()));
    }

    void stop() {
        hwnd = nullptr;
        for (auto &item : pending) item.second.deferral->Complete();
        pending.clear();
        if (controller) controller->Close();
        web.Reset();
        controller.Reset();
        environment.Reset();
        notify(id, "closed", 0, "");
    }
};

// The WinUI thread owns the windows and all WebView2 objects. Async completions only
// hold weak references, so a later window never inherits an earlier one's callbacks.
std::unordered_map<uint64_t, std::shared_ptr<Player>> players;

std::shared_ptr<Player> findPlayer(uint64_t key) {
    auto found = players.find(key);
    return found == players.end() ? nullptr : found->second;
}

LRESULT CALLBACK windowProc(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam) {
    auto key = static_cast<uint64_t>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    auto player = findPlayer(key);
    if (player && player->hwnd == hwnd) {
        switch (message) {
        case WM_SIZE:
            player->resize();
            return 0;
        case WM_MOVE:
            if (player->controller) player->controller->NotifyParentWindowPositionChanged();
            return 0;
        case WM_DPICHANGED: {
            auto rect = reinterpret_cast<RECT *>(lParam);
            SetWindowPos(hwnd, nullptr, rect->left, rect->top, rect->right - rect->left, rect->bottom - rect->top,
                         SWP_NOZORDER | SWP_NOACTIVATE);
            return 0;
        }
        case WM_SETFOCUS:
            if (player->controller) player->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
            return 0;
        case failed:
            if (player->error) player->notify(key, "error", 0, player->error);
            if (player->hwnd) DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            players.erase(key);
            player->stop();
            return 0;
        }
    }
    return DefWindowProcW(hwnd, message, wParam, lParam);
}
} // namespace

int PlayerOpen(uint64_t window, const char *title, const char *profile, const char *entry,
               const char *script, PlayerEvent notify) {
    if (!notify || !window || findPlayer(window)) return 0;
    auto player = std::make_shared<Player>();
    player->id = window;
    player->notify = notify;
    player->entry = wide(entry);
    auto path = player->entry.find(L'/', 8);
    auto folder = wide(profile);
    auto bridge = wide(script);
    if (folder.empty() || bridge.empty() || player->entry.compare(0, 8, L"https://") ||
        path == std::wstring::npos || path <= 16 || player->entry.compare(path - 8, 8, L".invalid")) return 0;
    auto host = player->entry.substr(8, path - 16);
    if (host.find_first_not_of(L"abcdefghijklmnopqrstuvwxyz0123456789-") != std::wstring::npos) return 0;
    player->origin = player->entry.substr(0, path);
    player->script = L"if(window===window.top && location.origin==='" + player->origin + L"'){\n"
        L"for(const k of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport','WebSocket',"
        L"'print','showOpenFilePicker','showSaveFilePicker','showDirectoryPicker'])"
        L" Object.defineProperty(window,k,{value:undefined,writable:false,configurable:false});\n" + bridge + L"\n}";

    WNDCLASSW cls{};
    cls.hInstance = GetModuleHandleW(nullptr);
    cls.lpfnWndProc = windowProc;
    cls.lpszClassName = windowClass;
    cls.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    cls.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return 0;
    auto hwnd = CreateWindowExW(0, windowClass, wide(title).c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                                CW_USEDEFAULT, CW_USEDEFAULT, 960, 700, nullptr, nullptr, cls.hInstance, nullptr);
    if (!hwnd) return 0;
    player->hwnd = hwnd;
    if (!player->start(folder.c_str())) {
        DestroyWindow(hwnd);
        return 0;
    }
    players.emplace(window, player);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, static_cast<LONG_PTR>(window));
    ShowWindow(hwnd, SW_SHOWNORMAL);
    return 1;
}

void PlayerClose(uint64_t window) {
    if (auto player = findPlayer(window)) DestroyWindow(player->hwnd);
}

void PlayerReply(uint64_t window, const char *json) {
    if (auto player = findPlayer(window); player && player->onEntry())
        player->web->PostWebMessageAsJson(wide(json).c_str());
}

void PlayerResource(uint64_t window, uint64_t request, const char *mime, const uint8_t *bytes, uint32_t count) {
    auto player = findPlayer(window);
    if (!player) return;
    auto found = player->pending.find(request);
    if (found == player->pending.end() || !found->second.resource) return;
    auto item = std::move(found->second);
    player->pending.erase(found);

    auto type = wide(mime);
    if (!player->error && !type.empty() && type.find_first_of(L"\r\n") == std::wstring::npos && (bytes || !count)) {
        std::wstring headers = L"Content-Type: " + type + L"\r\nContent-Length: " + std::to_wstring(count) +
            L"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-DNS-Prefetch-Control: off"
            L"\r\nCross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp"
            L"\r\nCross-Origin-Resource-Policy: cross-origin\r\nAccess-Control-Allow-Origin: " + player->origin +
            L"\r\nPermissions-Policy: camera=(self), microphone=(), display-capture=(), geolocation=(), payment=()"
            L"\r\nContent-Security-Policy: default-src 'none'; script-src https: 'unsafe-inline' 'unsafe-eval' blob:; "
            L"style-src https: 'unsafe-inline'; img-src https: data: blob:; media-src https: data: blob:; "
            L"font-src https: data:; connect-src https: data: blob:; base-uri 'none'; frame-ancestors 'none'; "
            L"frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; form-action 'none'";
        ComPtr<IStream> stream;
        stream.Attach(SHCreateMemStream(bytes, count));
        ComPtr<ICoreWebView2WebResourceResponse> response;
        if (stream && SUCCEEDED(player->environment->CreateWebResourceResponse(
                stream.Get(), 200, L"OK", headers.c_str(), &response)) && response)
            item.resource->put_Response(response.Get());
    }
    item.deferral->Complete();
}

void PlayerCamera(uint64_t window, uint64_t request, int allow) {
    auto player = findPlayer(window);
    if (!player) return;
    auto found = player->pending.find(request);
    if (found == player->pending.end() || !found->second.camera) return;
    auto item = std::move(found->second);
    player->pending.erase(found);
    if (allow && player->onEntry()) item.camera->put_State(COREWEBVIEW2_PERMISSION_STATE_ALLOW);
    item.deferral->Complete();
}
