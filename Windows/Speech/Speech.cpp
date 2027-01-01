// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "whisper.h"
#include <algorithm>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#if defined(_M_X64) && !defined(SPEECH_AVX2)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <intrin.h>

// Windows checks that the OS saves YMM registers. Check the other features used by /arch:AVX2 too.
extern "C" __declspec(dllexport) bool NoodleSupportsAVX2() noexcept {
    if (!IsProcessorFeaturePresent(PF_AVX2_INSTRUCTIONS_AVAILABLE)) return false;
    int cpu[4];
    __cpuid(cpu, 1);
    constexpr int required = (1 << 12) | (1 << 20) | (1 << 23) | (1 << 29); // FMA, SSE4.2, POPCNT, F16C
    if ((cpu[2] & required) != required) return false;
    __cpuidex(cpu, 7, 0);
    return (cpu[1] & 0x128) == 0x128; // BMI1, AVX2 and BMI2
}
#endif

// The app has already verified the model bytes. No paths or audio files cross this boundary.
extern "C" __declspec(dllexport) bool NoodleTranscribe(void *model, size_t length, const int16_t *pcm, int count,
    int threads, bool (*cancel)(void *), void (*result)(void *, const char *, const char *), void *context) noexcept {
    try {
        if (!model || !length || !pcm || count <= 0 || cancel(context)) return false;
        auto config = whisper_context_default_params();
        config.use_gpu = false;
        std::unique_ptr<whisper_context, decltype(&whisper_free)> engine(
            whisper_init_from_buffer_with_params(model, length, config), whisper_free);
        if (!engine || cancel(context)) return false;
        std::vector<float> samples(count);
        std::transform(pcm, pcm + count, samples.begin(), [](int16_t s) { return s / 32768.0f; });
        auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
        params.n_threads = std::clamp(threads, 1, 6);
        params.language = "auto";
        params.translate = false;
        params.print_progress = params.print_realtime = params.print_timestamps = false;
        params.no_timestamps = true;
        params.abort_callback = cancel;
        params.abort_callback_user_data = context;
        if (whisper_full(engine.get(), params, samples.data(), count) != 0 || cancel(context)) return false;
        std::string text;
        for (int i = 0; i < whisper_full_n_segments(engine.get()); ++i) {
            if (whisper_full_get_segment_no_speech_prob(engine.get(), i) < params.no_speech_thold)
                text += whisper_full_get_segment_text(engine.get(), i);
        }
        if (text.empty()) return false;
        result(context, text.c_str(), whisper_lang_str(whisper_full_lang_id(engine.get())));
        return true;
    } catch (...) {
        return false;
    }
}
