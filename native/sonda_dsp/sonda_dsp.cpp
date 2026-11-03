// Sonda's native sound helpers, called from Dart through dart:ffi.
//
// sonda_stretch: time-stretch and transpose a whole buffer at once with
// Signalsmith Stretch (MIT), the quality a mashup needs for voices.
#include "signalsmith-stretch/signalsmith-stretch.h"

#include <vector>

#if defined(_WIN32)
#define SONDA_EXPORT extern "C" __declspec(dllexport)
#else
#define SONDA_EXPORT extern "C" __attribute__((visibility("default"))) __attribute__((used))
#endif

// Planar buffers: channel c of `in` starts at in + c * inFrames (same for
// out). The output has the downbeats where the input had them: the
// library's latency is compensated. `formants` keeps a voice's timbre when
// it is transposed. Returns 1, or 0 if the input is too short to process.
SONDA_EXPORT int sonda_stretch(const float* in, int channels, int inFrames,
                               float* out, int outFrames, float semitones,
                               int formants, int sampleRate) {
  if (channels <= 0 || inFrames <= 0 || outFrames <= 0) return 0;
  signalsmith::stretch::SignalsmithStretch<float> s;
  s.presetDefault(channels, (float)sampleRate);
  s.setTransposeSemitones(semitones);
  if (formants) s.setFormantFactor(1, true);
  std::vector<const float*> ins(channels);
  std::vector<float*> outs(channels);
  for (int c = 0; c < channels; ++c) {
    ins[c] = in + (size_t)c * inFrames;
    outs[c] = out + (size_t)c * outFrames;
  }
  return s.exact(ins.data(), inFrames, outs.data(), outFrames) ? 1 : 0;
}

// The version of this library, to check the Dart side matches.
SONDA_EXPORT int sonda_dsp_version() { return 1; }
