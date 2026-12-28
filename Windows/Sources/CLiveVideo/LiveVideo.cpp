// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "LiveVideo.h"
#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <codecapi.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>
#include <new>

using Microsoft::WRL::ComPtr;
#define CHECK(call) do { HRESULT hr_ = (call); if (FAILED(hr_)) return hr_; } while (0)

// Media Foundation is optional on Windows N. Import no functions from its DLLs when the app starts.
struct LiveVideo {
    HMODULE platform = nullptr;
    decltype(&MFStartup) startup = nullptr;
    decltype(&MFShutdown) shutdown = nullptr;
    decltype(&MFCreateSample) createSample = nullptr;
    decltype(&MFCreateMemoryBuffer) createBuffer = nullptr;
    decltype(&MFCreateMediaType) createType = nullptr;
    bool com = false, started = false;
    ComPtr<IMFTransform> decoder, processor;
    ComPtr<IMFMediaBuffer> picture;
    UINT32 width = 0, height = 0;

    ~LiveVideo() {
        unlock();
        processor.Reset();
        decoder.Reset();
        if (started) shutdown();
        if (platform) FreeLibrary(platform);
        if (com) CoUninitialize();
    }

    void unlock() {
        if (picture) {
            picture->Unlock();
            picture.Reset();
        }
    }

    HRESULT open() {
        HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) return hr;
        com = SUCCEEDED(hr);
        platform = LoadLibraryExW(L"mfplat.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!platform) return HRESULT_FROM_WIN32(GetLastError());
        startup = (decltype(startup))GetProcAddress(platform, "MFStartup");
        shutdown = (decltype(shutdown))GetProcAddress(platform, "MFShutdown");
        createSample = (decltype(createSample))GetProcAddress(platform, "MFCreateSample");
        createBuffer = (decltype(createBuffer))GetProcAddress(platform, "MFCreateMemoryBuffer");
        createType = (decltype(createType))GetProcAddress(platform, "MFCreateMediaType");
        if (!startup || !shutdown || !createSample || !createBuffer || !createType) return E_NOINTERFACE;
        CHECK(startup(MF_VERSION, MFSTARTUP_LITE));
        started = true;
        CHECK(CoCreateInstance(CLSID_CMSH264DecoderMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&decoder)));
        ComPtr<ICodecAPI> codec;
        if (SUCCEEDED(decoder.As(&codec))) {
            VARIANT low = {};
            // The Microsoft H.264 decoder uses VT_UI4, unlike the encoder's VT_BOOL.
            low.vt = VT_UI4;
            low.ulVal = 1;
            CHECK(codec->SetValue(&CODECAPI_AVLowLatencyMode, &low));
        }
        ComPtr<IMFMediaType> input;
        CHECK(createType(&input));
        CHECK(input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
        CHECK(input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264));
        CHECK(decoder->SetInputType(0, input.Get(), 0));
        CHECK(format());
        return begin(decoder.Get());
    }

    HRESULT begin(IMFTransform *transform) {
        CHECK(transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
        return transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    }

    // The first type is a placeholder until the SPS arrives. A resize can change it again.
    HRESULT format() {
        ComPtr<IMFMediaType> type;
        for (DWORD i = 0; ; ++i) {
            CHECK(decoder->GetOutputAvailableType(0, i, type.ReleaseAndGetAddressOf()));
            GUID subtype;
            CHECK(type->GetGUID(MF_MT_SUBTYPE, &subtype));
            if (subtype == MFVideoFormat_NV12) break;
        }
        UINT64 dimensions;
        CHECK(type->GetUINT64(MF_MT_FRAME_SIZE, &dimensions));
        width = UINT32(dimensions >> 32);
        height = UINT32(dimensions);
        if (!width || !height || width > 8192 || height > 8192 || width * height > 4096 * 4096)
            return MF_E_INVALIDMEDIATYPE;
        // A 1080p stream often decodes to 1088 lines, with the padded rows outside its display aperture.
        MFVideoArea area = {};
        if (SUCCEEDED(type->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE, (BYTE *)&area, sizeof(area), nullptr))
            && area.Area.cx > 0 && area.Area.cy > 0 && UINT32(area.Area.cx) <= width && UINT32(area.Area.cy) <= height) {
            width = area.Area.cx;
            height = area.Area.cy;
            dimensions = (UINT64(width) << 32) | height;
        }
        CHECK(decoder->SetOutputType(0, type.Get(), 0));
        processor.Reset();
        CHECK(CoCreateInstance(CLSID_VideoProcessorMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&processor)));
        ComPtr<IMFAttributes> attributes;
        if (SUCCEEDED(processor->GetAttributes(&attributes))) attributes->SetUINT32(MF_XVP_DISABLE_FRC, TRUE);
        CHECK(processor->SetInputType(0, type.Get(), 0));
        ComPtr<IMFMediaType> rgb;
        CHECK(createType(&rgb));
        CHECK(rgb->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
        CHECK(rgb->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_ARGB32));
        CHECK(rgb->SetUINT64(MF_MT_FRAME_SIZE, dimensions));
        CHECK(rgb->SetUINT32(MF_MT_DEFAULT_STRIDE, width * 4));
        CHECK(rgb->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
        UINT64 ratio;
        if (SUCCEEDED(type->GetUINT64(MF_MT_FRAME_RATE, &ratio))) rgb->SetUINT64(MF_MT_FRAME_RATE, ratio);
        if (SUCCEEDED(type->GetUINT64(MF_MT_PIXEL_ASPECT_RATIO, &ratio))) rgb->SetUINT64(MF_MT_PIXEL_ASPECT_RATIO, ratio);
        CHECK(processor->SetOutputType(0, rgb.Get(), 0));
        return begin(processor.Get());
    }

    HRESULT sample(DWORD bytes, IMFSample **result) {
        ComPtr<IMFMediaBuffer> buffer;
        CHECK(createBuffer(bytes, &buffer));
        ComPtr<IMFSample> value;
        CHECK(createSample(&value));
        CHECK(value->AddBuffer(buffer.Get()));
        *result = value.Detach();
        return S_OK;
    }

    HRESULT output(IMFTransform *transform, ComPtr<IMFSample>& value) {
        MFT_OUTPUT_STREAM_INFO info = {};
        CHECK(transform->GetOutputStreamInfo(0, &info));
        MFT_OUTPUT_DATA_BUFFER data = {};
        if (!(info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
            CHECK(sample(info.cbSize, &value));
            data.pSample = value.Get();
        }
        DWORD status = 0;
        HRESULT hr = transform->ProcessOutput(0, 1, &data, &status);
        if (data.pEvents) data.pEvents->Release();
        if (!value) value.Attach(data.pSample);
        if (SUCCEEDED(hr) && !value) return E_UNEXPECTED;
        return hr;
    }

    HRESULT decode(const BYTE *bytes, DWORD length, uint64_t sequence, LiveFrame *frame) {
        unlock();
        ComPtr<IMFSample> input;
        CHECK(sample(length, &input));
        ComPtr<IMFMediaBuffer> buffer;
        CHECK(input->GetBufferByIndex(0, &buffer));
        BYTE *data;
        CHECK(buffer->Lock(&data, nullptr, nullptr));
        memcpy(data, bytes, length);
        CHECK(buffer->Unlock());
        CHECK(buffer->SetCurrentLength(length));
        // The H.264 decoder stamps each result with the corresponding input's time.
        CHECK(input->SetSampleTime(LONGLONG(sequence * 333333)));
        CHECK(input->SetSampleDuration(333333));
        CHECK(decoder->ProcessInput(0, input.Get(), 0));
        for (;;) {
            ComPtr<IMFSample> nv12;
            HRESULT hr = output(decoder.Get(), nv12);
            if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
                CHECK(format());
                continue;
            }
            if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) return S_OK;
            CHECK(hr);
            CHECK(processor->ProcessInput(0, nv12.Get(), 0));
            ComPtr<IMFSample> rgb;
            hr = output(processor.Get(), rgb);
            if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) continue;
            CHECK(hr);
            unlock();
            ComPtr<IMFMediaBuffer> pixels;
            CHECK(rgb->ConvertToContiguousBuffer(&pixels));
            DWORD count = 0;
            CHECK(pixels->GetCurrentLength(&count));
            if (count < width * height * 4) return MF_E_BUFFERTOOSMALL;
            CHECK(pixels->Lock(&frame->pixels, nullptr, nullptr));
            picture = pixels;
            frame->width = width;
            frame->height = height;
            LONGLONG time;
            frame->sequence = SUCCEEDED(rgb->GetSampleTime(&time)) ? uint64_t(time / 333333) : sequence;
        }
    }
};

int32_t LiveVideoOpen(LiveVideo **decoder) {
    auto *video = new (std::nothrow) LiveVideo();
    if (!video) return E_OUTOFMEMORY;
    HRESULT hr = video->open();
    if (FAILED(hr)) delete video;
    else *decoder = video;
    return hr;
}

int32_t LiveVideoDecode(LiveVideo *decoder, const uint8_t *data, uint32_t length, uint64_t sequence, LiveFrame *frame) {
    *frame = {};
    return decoder->decode(data, length, sequence, frame);
}

void LiveVideoClose(LiveVideo *decoder) { delete decoder; }
