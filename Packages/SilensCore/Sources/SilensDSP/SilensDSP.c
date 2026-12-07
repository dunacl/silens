#include "SilensDSP.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct SilensDSP {
    _Atomic float targetGain;
    _Atomic float panL;
    _Atomic float panR;
    _Atomic float smoothK;
    _Atomic bool tapNonInterleaved;
    _Atomic float currentGain;   // written by render (and before start)
    _Atomic bool signalSeen;
    _Atomic uint64_t callbacks;
};

static const float kSmoothingSeconds = 0.015f;
static const float kKnee = 0.9f;

static inline float clampf(float x, float lo, float hi) { return x < lo ? lo : (x > hi ? hi : x); }

static float smoothing_coefficient(double rate) {
    if (!(rate > 0)) rate = 48000;
    return 1.0f - expf(-1.0f / (kSmoothingSeconds * (float)rate));
}

SilensDSP *silens_dsp_create(double sampleRate) {
    SilensDSP *dsp = calloc(1, sizeof(SilensDSP));
    if (!dsp) abort();
    atomic_init(&dsp->targetGain, 1.0f);
    atomic_init(&dsp->panL, 1.0f);
    atomic_init(&dsp->panR, 1.0f);
    atomic_init(&dsp->smoothK, smoothing_coefficient(sampleRate));
    atomic_init(&dsp->tapNonInterleaved, false);
    atomic_init(&dsp->currentGain, 1.0f);
    atomic_init(&dsp->signalSeen, false);
    atomic_init(&dsp->callbacks, 0);
    return dsp;
}

void silens_dsp_destroy(SilensDSP *dsp) { free(dsp); }

void silens_dsp_set_gain(SilensDSP *dsp, float gain) {
    if (isnan(gain)) gain = 1.0f;
    atomic_store_explicit(&dsp->targetGain, clampf(gain, 0.0f, 2.0f), memory_order_relaxed);
}

void silens_dsp_set_pan(SilensDSP *dsp, float pan) {
    if (isnan(pan)) pan = 0.0f;
    pan = clampf(pan, -1.0f, 1.0f);
    atomic_store_explicit(&dsp->panL, pan <= 0 ? 1.0f : 1.0f - pan, memory_order_relaxed);
    atomic_store_explicit(&dsp->panR, pan >= 0 ? 1.0f : 1.0f + pan, memory_order_relaxed);
}

void silens_dsp_set_current_gain(SilensDSP *dsp, float gain) {
    atomic_store_explicit(&dsp->currentGain, clampf(isnan(gain) ? 1.0f : gain, 0.0f, 2.0f), memory_order_relaxed);
}

void silens_dsp_set_sample_rate(SilensDSP *dsp, double sampleRate) {
    atomic_store_explicit(&dsp->smoothK, smoothing_coefficient(sampleRate), memory_order_relaxed);
}

void silens_dsp_set_tap_non_interleaved(SilensDSP *dsp, bool nonInterleaved) {
    atomic_store_explicit(&dsp->tapNonInterleaved, nonInterleaved, memory_order_relaxed);
}

bool silens_dsp_take_signal_seen(SilensDSP *dsp) {
    return atomic_exchange_explicit(&dsp->signalSeen, false, memory_order_relaxed);
}

float silens_dsp_current_gain(const SilensDSP *dsp) {
    return atomic_load_explicit(&((SilensDSP *)dsp)->currentGain, memory_order_relaxed);
}

uint64_t silens_dsp_callbacks(const SilensDSP *dsp) {
    return atomic_load_explicit(&((SilensDSP *)dsp)->callbacks, memory_order_relaxed);
}

float silens_dsp_soft_clip(float x) {
    float a = fabsf(x);
    if (a <= kKnee) return x;
    float y = kKnee + (1.0f - kKnee) * tanhf((a - kKnee) / (1.0f - kKnee));
    return x < 0 ? -y : y;
}

// MARK: Real-time path — no allocation, no locks, no system calls besides memset.

void silens_dsp_render(SilensDSP *dsp, const AudioBufferList *input, AudioBufferList *output) {
    atomic_fetch_add_explicit(&dsp->callbacks, 1, memory_order_relaxed);

    for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
        if (output->mBuffers[b].mData) memset(output->mBuffers[b].mData, 0, output->mBuffers[b].mDataByteSize);
    }

    // Tap input: the last buffer (interleaved stereo) or the last two (non-interleaved L, R).
    bool tapNonInter = atomic_load_explicit(&dsp->tapNonInterleaved, memory_order_relaxed);
    UInt32 tapBuffers = tapNonInter ? 2 : 1;
    if (input->mNumberBuffers < tapBuffers || output->mNumberBuffers < 1) return;
    UInt32 first = input->mNumberBuffers - tapBuffers;
    const float *inL, *inR;
    size_t inStride, inFrames;
    if (tapNonInter) {
        inL = input->mBuffers[first].mData;
        inR = input->mBuffers[first + 1].mData;
        inStride = 1;
        size_t fl = input->mBuffers[first].mDataByteSize / sizeof(float);
        size_t fr = input->mBuffers[first + 1].mDataByteSize / sizeof(float);
        inFrames = fl < fr ? fl : fr;
    } else {
        UInt32 ch = input->mBuffers[first].mNumberChannels;
        inStride = ch < 1 ? 1 : ch;
        inL = input->mBuffers[first].mData;
        inR = (inL && inStride >= 2) ? inL + 1 : inL;   // a mono tap feeds both sides
        inFrames = input->mBuffers[first].mDataByteSize / sizeof(float) / inStride;
    }
    if (!inL || !inR) return;

    // Output: one interleaved buffer with n channels, or non-interleaved buffers (first two used).
    bool outNonInter = output->mNumberBuffers >= 2 && output->mBuffers[0].mNumberChannels == 1;
    UInt32 outCh0 = output->mBuffers[0].mNumberChannels;
    size_t outStride = outNonInter ? 1 : (outCh0 < 1 ? 1 : outCh0);
    float *o0 = output->mBuffers[0].mData;
    if (!o0) return;
    float *o1 = outNonInter ? output->mBuffers[1].mData : (outStride >= 2 ? o0 + 1 : NULL);
    if (outNonInter && !o1) return;
    size_t outFrames = output->mBuffers[0].mDataByteSize / sizeof(float) / outStride;
    if (outNonInter) {
        size_t f1 = output->mBuffers[1].mDataByteSize / sizeof(float);
        if (f1 < outFrames) outFrames = f1;
    }
    size_t frames = inFrames < outFrames ? inFrames : outFrames;

    float g = atomic_load_explicit(&dsp->currentGain, memory_order_relaxed);
    float target = atomic_load_explicit(&dsp->targetGain, memory_order_relaxed);
    float k = atomic_load_explicit(&dsp->smoothK, memory_order_relaxed);
    float pl = atomic_load_explicit(&dsp->panL, memory_order_relaxed);
    float pr = atomic_load_explicit(&dsp->panR, memory_order_relaxed);
    bool boost = (g > 1.0f) || (target > 1.0f);
    bool signal = false;

    for (size_t i = 0; i < frames; i++) {
        float l = inL[i * inStride], r = inR[i * inStride];
        signal |= (l != 0.0f) | (r != 0.0f);
        g += (target - g) * k;
        float yl = l * g * pl, yr = r * g * pr;
        if (boost) { yl = silens_dsp_soft_clip(yl); yr = silens_dsp_soft_clip(yr); }
        if (o1) {
            o0[i * outStride] = yl;
            o1[i * outStride] = yr;
        } else {
            o0[i * outStride] = 0.5f * (yl + yr);   // mono device (e.g. Bluetooth headset mode)
        }
    }
    if (frames == 0) {
        // Nothing to render; still let the gain settle so a fade isn't stuck.
        g = target;
    }
    // Float precision stalls a one-pole ~2e-5 short of its target; snap within 1e-4 (−80 dB, inaudible).
    if (fabsf(target - g) < 1e-4f) g = target;
    atomic_store_explicit(&dsp->currentGain, g, memory_order_relaxed);
    if (signal) atomic_store_explicit(&dsp->signalSeen, true, memory_order_relaxed);
}
