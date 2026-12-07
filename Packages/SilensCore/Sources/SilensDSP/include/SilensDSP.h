// SilensDSP — the real-time render kernel for per-app volume (PLAN §3 "Real-time audio rules").
//
// Written in C so the IOProc path is allocation-free, lock-free and ARC-free by construction.
// The state is opaque: create/destroy and all setters run on non-real-time threads; only
// silens_dsp_render runs on Core Audio's IO thread. Parameters cross threads through C11 atomics
// (relaxed ordering: each value is independent and a one-buffer delay is inaudible).
#ifndef SILENS_DSP_H
#define SILENS_DSP_H

#include <CoreAudio/CoreAudioTypes.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SilensDSP SilensDSP;

/// Allocates and initialises a state (gain 1, centre pan, current gain 1). Not real-time safe.
SilensDSP *_Nonnull silens_dsp_create(double sampleRate);
/// Frees a state. Call only after the IOProc using it has been stopped and destroyed.
void silens_dsp_destroy(SilensDSP *_Nonnull dsp);

/// Target gain, clamped to 0…2. The rendered gain follows it with a one-pole smoother (τ ≈ 15 ms).
void silens_dsp_set_gain(SilensDSP *_Nonnull dsp, float gain);
/// Stereo balance, clamped to −1 (left) … +1 (right). Centre = both channels at unity.
void silens_dsp_set_pan(SilensDSP *_Nonnull dsp, float pan);
/// Jumps the rendered gain (no smoothing), e.g. 0 before a fade-in. Use before the IOProc starts.
void silens_dsp_set_current_gain(SilensDSP *_Nonnull dsp, float gain);
/// Recomputes the smoothing coefficient for a new device rate.
void silens_dsp_set_sample_rate(SilensDSP *_Nonnull dsp, double sampleRate);
/// Tap stream layout: true = two mono buffers (L, R), false = one interleaved stereo buffer.
/// The tap's buffers are the last input buffers of the aggregate (after the main device's own inputs).
void silens_dsp_set_tap_non_interleaved(SilensDSP *_Nonnull dsp, bool nonInterleaved);

/// Real-time: reads the tap from `input`, writes gain/pan/soft-clip to `output` (zeroed first).
/// Output may be interleaved (n channels; mono devices get (L+R)/2) or non-interleaved (≥ 1 buffers).
void silens_dsp_render(SilensDSP *_Nonnull dsp, const AudioBufferList *_Nonnull input,
                       AudioBufferList *_Nonnull output);

/// True if any non-zero tap sample arrived since the last call (then resets). Permission denied ⇒ digital silence.
bool silens_dsp_take_signal_seen(SilensDSP *_Nonnull dsp);
/// Gain the kernel is currently rendering (after smoothing).
float silens_dsp_current_gain(const SilensDSP *_Nonnull dsp);
/// Number of render calls so far.
uint64_t silens_dsp_callbacks(const SilensDSP *_Nonnull dsp);

/// Soft limiter used above unity gain: identity up to the knee (0.9), tanh-shaped to ±1 above it.
float silens_dsp_soft_clip(float x);

#ifdef __cplusplus
}
#endif

#endif
