// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "VoiceCapture.h"
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;
#define CHECK(call) do { HRESULT status = (call); if (FAILED(status)) return status; } while (0)

// Shared mode leaves the default microphone available to calls. Let the Windows audio engine
// convert its native format to mono 16-bit PCM, so the saved wave and meter use the same samples.
static HRESULT record(void *context, VoiceSamples receive) {
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDevice> microphone;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> capture;
    CHECK(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&devices)));
    CHECK(devices->GetDefaultAudioEndpoint(eCapture, eConsole, &microphone));
    CHECK(microphone->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, &client));
    WAVEFORMATEX format = {WAVE_FORMAT_PCM, 1, 16000, 32000, 2, 16, 0};
    CHECK(client->Initialize(AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
        2000000, 0, &format, nullptr));
    CHECK(client->GetService(IID_PPV_ARGS(&capture)));
    if (!receive(context, nullptr, 0)) return S_OK;
    CHECK(client->Start());
    ULONGLONG last = GetTickCount64();
    while (receive(context, nullptr, 0)) {
        BYTE *data = nullptr;
        UINT32 frames = 0;
        DWORD flags = 0;
        CHECK(capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr));
        if (!frames) {
            if (GetTickCount64() - last > 3000) return AUDCLNT_E_DEVICE_INVALIDATED;
            Sleep(15);
            continue;
        }
        last = GetTickCount64();
        auto samples = flags & AUDCLNT_BUFFERFLAGS_SILENT ? nullptr : reinterpret_cast<const int16_t *>(data);
        bool more = receive(context, samples, frames) != 0;
        CHECK(capture->ReleaseBuffer(frames));
        if (!more) break;
    }
    return client->Stop();
}

int32_t VoiceCaptureRun(void *context, VoiceSamples receive) {
    CHECK(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
    HRESULT result = record(context, receive);
    CoUninitialize();
    return result;
}
