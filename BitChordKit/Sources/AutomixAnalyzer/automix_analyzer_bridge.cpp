/*
 * Ported from Orchard (https://github.com/SFG5453/Orchard).
 *
 * Copyright (C) 2026 SFG545 (original Orchard implementation)
 * Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
 *
 * Orchard's original source is licensed under the GNU Affero General Public
 * License, version 3 or later. Per AGPLv3 section 13, this file is combined
 * here into BitChord -- a work licensed under the GNU General Public
 * License, version 3 or later -- and remains itself governed by the AGPLv3
 * as part of that combination.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
 * General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

// Zero-copy C bridge to the native Automix analyzer returning typed C structs.

#include "AutomixAnalyzer.h"

#include <array>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "analyzer/audio_analysis.h"
#include "analyzer/float_view.h"
#include "analyzer/mel_spectrogram.h"
#include "analyzer/resampler.h"
#include "analyzer/vocal_spectrogram.h"

namespace {

char* DuplicateString(const std::string& value) {
  auto* buffer = static_cast<char*>(std::malloc(value.size() + 1));
  if (buffer == nullptr) return nullptr;
  std::memcpy(buffer, value.c_str(), value.size() + 1);
  return buffer;
}

double* CopyDoubles(const std::vector<double>& values, size_t* out_count) {
  *out_count = 0;
  if (values.empty()) return nullptr;
  auto* buffer = static_cast<double*>(std::malloc(values.size() * sizeof(double)));
  if (buffer == nullptr) return nullptr;
  std::memcpy(buffer, values.data(), values.size() * sizeof(double));
  *out_count = values.size();
  return buffer;
}

bc_automix_energy_point* CopyEnergyCurve(
    const std::vector<bitchord::smart::EnergyPoint>& points,
    size_t* out_count) {
  *out_count = 0;
  if (points.empty()) return nullptr;
  auto* buffer = static_cast<bc_automix_energy_point*>(
      std::malloc(points.size() * sizeof(bc_automix_energy_point)));
  if (buffer == nullptr) return nullptr;
  for (size_t index = 0; index < points.size(); ++index) {
    buffer[index].time = points[index].time;
    buffer[index].energy = points[index].energy;
  }
  *out_count = points.size();
  return buffer;
}

bc_automix_cue_point* CopyCuePoints(
    const std::vector<bitchord::smart::MixCuePoint>& points,
    size_t* out_count) {
  *out_count = 0;
  if (points.empty()) return nullptr;
  auto* buffer = static_cast<bc_automix_cue_point*>(
      std::calloc(points.size(), sizeof(bc_automix_cue_point)));
  if (buffer == nullptr) return nullptr;
  for (size_t index = 0; index < points.size(); ++index) {
    buffer[index].time = points[index].time;
    buffer[index].score = points[index].score;
    buffer[index].type = DuplicateString(points[index].type);
  }
  *out_count = points.size();
  return buffer;
}

void FreeCuePoints(const bc_automix_cue_point* points, size_t count) {
  if (points == nullptr) return;
  auto* mutable_points = const_cast<bc_automix_cue_point*>(points);
  for (size_t index = 0; index < count; ++index) {
    std::free(const_cast<char*>(mutable_points[index].type));
  }
  std::free(mutable_points);
}

// Hands a vector's contents to C as a malloc'd buffer the Swift side frees
// with bc_automix_free. Empty means "declined", which C states as NULL.
float* CopyOut(const std::vector<float>& values, size_t* out_count) {
  if (out_count != nullptr) *out_count = 0;
  if (values.empty()) return nullptr;
  auto* buffer = static_cast<float*>(std::malloc(values.size() * sizeof(float)));
  if (buffer == nullptr) return nullptr;
  std::memcpy(buffer, values.data(), values.size() * sizeof(float));
  if (out_count != nullptr) *out_count = values.size();
  return buffer;
}

}  // namespace

extern "C" {

double bc_automix_analysis_sample_rate(void) {
  // The rate the analyzer's window and hop constants assume; the Android
  // bridge hard-codes the same number.
  return 11025.0;
}

bc_automix_result* bc_automix_analyze(const float* samples,
                                      size_t count,
                                      double sample_rate,
                                      double duration_seconds) {
  try {
    const bitchord::smart::FloatView input(samples, count);
    const bitchord::smart::AnalysisResult result =
        bitchord::smart::AnalyzeAudio(input, sample_rate, duration_seconds);

    auto* out = static_cast<bc_automix_result*>(std::calloc(1, sizeof(bc_automix_result)));
    if (out == nullptr) return nullptr;

    out->duration = result.duration;
    out->bpm = result.bpm;
    out->beat_interval = result.beat_interval;
    out->first_beat = result.first_beat;
    out->beat_confidence = result.beat_confidence;
    out->key = DuplicateString(result.key);
    out->key_confidence = result.key_confidence;
    out->audible_start_time = result.audible_start_time;
    out->pickup_time = result.pickup_time;
    out->intro_end_time = result.intro_end_time;
    out->outro_start_time = result.outro_start_time;
    out->content_end_time = result.content_end_time;
    out->mix_in_time = result.mix_in_time;
    out->mix_out_time = result.mix_out_time;
    out->vocal_probability = result.vocal_probability;

    out->downbeats = CopyDoubles(result.downbeats, &out->downbeats_count);
    out->phrase_boundaries = CopyDoubles(result.phrase_boundaries, &out->phrase_boundaries_count);
    out->vocal_activity_mask = CopyDoubles(result.vocal_activity_mask, &out->vocal_activity_mask_count);
    out->energy_curve = CopyEnergyCurve(result.energy_curve, &out->energy_curve_count);
    out->low_energy_curve = CopyEnergyCurve(result.low_energy_curve, &out->low_energy_curve_count);
    out->mix_in_candidates = CopyCuePoints(result.mix_in_candidates, &out->mix_in_candidates_count);
    out->mix_out_candidates = CopyCuePoints(result.mix_out_candidates, &out->mix_out_candidates_count);
    return out;
  } catch (...) {
    return nullptr;
  }
}

void bc_automix_free_result(bc_automix_result* result) {
  if (result == nullptr) return;
  std::free(const_cast<char*>(result->key));
  std::free(const_cast<double*>(result->downbeats));
  std::free(const_cast<double*>(result->phrase_boundaries));
  std::free(const_cast<double*>(result->vocal_activity_mask));
  std::free(const_cast<bc_automix_energy_point*>(result->energy_curve));
  std::free(const_cast<bc_automix_energy_point*>(result->low_energy_curve));
  FreeCuePoints(result->mix_in_candidates, result->mix_in_candidates_count);
  FreeCuePoints(result->mix_out_candidates, result->mix_out_candidates_count);
  std::free(result);
}

float* bc_automix_resample(const float* samples,
                           size_t count,
                           double input_rate,
                           double output_rate,
                           size_t* out_count) {
  if (out_count != nullptr) *out_count = 0;
  try {
    const std::vector<float> resampled = bitchord::smart::Resample(
        bitchord::smart::FloatView(samples, count), input_rate, output_rate);
    return CopyOut(resampled, out_count);
  } catch (...) {
    return nullptr;
  }
}

float* bc_automix_beat_spectrogram(const float* samples,
                                   size_t count,
                                   double sample_rate,
                                   size_t* out_frames) {
  if (out_frames != nullptr) *out_frames = 0;
  try {
    const bitchord::smart::BeatSpectrogram spectrogram = bitchord::smart::ComputeBeatSpectrogram(
        bitchord::smart::FloatView(samples, count), sample_rate);
    size_t produced = 0;
    float* buffer = CopyOut(spectrogram.values, &produced);
    if (buffer != nullptr && out_frames != nullptr) *out_frames = spectrogram.frames;
    return buffer;
  } catch (...) {
    return nullptr;
  }
}

size_t bc_automix_beat_spectrogram_mels(void) {
  return bitchord::smart::kBeatSpectrogramMels;
}

double bc_automix_beat_spectrogram_sample_rate(void) {
  return bitchord::smart::kBeatSpectrogramSampleRate;
}

size_t bc_automix_beat_spectrogram_hop(void) {
  return bitchord::smart::kBeatSpectrogramHop;
}

float* bc_automix_vocal_spectrogram(const float* left,
                                    const float* right,
                                    size_t count,
                                    double sample_rate,
                                    size_t* out_frames) {
  if (out_frames != nullptr) *out_frames = 0;
  // Zero-copy planar float views: caller already holds left and right apart.
  try {
    const std::array<bitchord::smart::FloatView, bitchord::smart::kVocalSpectrogramChannels> channels = {
        bitchord::smart::FloatView(left, count),
        bitchord::smart::FloatView(right, count),
    };
    const bitchord::smart::VocalSpectrogram spectrogram =
        bitchord::smart::ComputeVocalSpectrogram(channels, sample_rate);
    size_t produced = 0;
    float* buffer = CopyOut(spectrogram.values, &produced);
    if (buffer != nullptr && out_frames != nullptr) *out_frames = spectrogram.frames;
    return buffer;
  } catch (...) {
    return nullptr;
  }
}

size_t bc_automix_vocal_spectrogram_bins(void) {
  return bitchord::smart::kVocalSpectrogramBins;
}

double bc_automix_vocal_spectrogram_sample_rate(void) {
  return bitchord::smart::kVocalSpectrogramSampleRate;
}

size_t bc_automix_vocal_spectrogram_hop(void) {
  return bitchord::smart::kVocalSpectrogramHop;
}

size_t bc_automix_vocal_spectrogram_fft_size(void) {
  return bitchord::smart::kVocalSpectrogramFft;
}

void bc_automix_free(void* pointer) {
  std::free(pointer);
}

}  // extern "C"
