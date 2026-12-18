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

// Plain C face of the native Automix analyzer (analyzer/*.cpp, kept as the
// Android build compiles it).
//
// This is the iOS counterpart of app/src/main/cpp/jni/*.cpp. It is C rather
// than C++ on purpose: Swift imports a C header as an ordinary Clang module,
// so nothing that depends on the Automix module has to turn on Swift/C++
// interoperability to use it.
//
// Ownership: every pointer returned here is allocated with malloc and must be
// released with bc_automix_free. A NULL return always means "no result" (the
// analyzer declined the input, or allocation failed), never an error to throw;
// the Swift side reads it as "no evidence", which is what the transition
// policy already degrades on.
//
// Every call borrows its input only until it returns and is reentrant. The
// work is O(n) to O(n log n) and allocates, so it belongs on a worker thread,
// never on a real-time audio thread.

#ifndef BITCHORD_AUTOMIX_ANALYZER_H
#define BITCHORD_AUTOMIX_ANALYZER_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The rate the whole-track analyzer's window and hop constants assume (11,025 Hz).
double bc_automix_analysis_sample_rate(void);

typedef struct {
  double time;
  double energy;
} bc_automix_energy_point;

typedef struct {
  double time;
  double score;
  const char *type;
} bc_automix_cue_point;

/// Typed result struct returned by `bc_automix_analyze`, eliminating locale-sensitive JSON
/// formatting and parsing across the Swift/C boundary. Free with `bc_automix_free_result`.
typedef struct {
  double duration;
  double bpm;
  double beat_interval;
  double first_beat;
  double beat_confidence;
  const char *key;
  double key_confidence;
  double audible_start_time;
  double pickup_time;
  double intro_end_time;
  double outro_start_time;
  double content_end_time;
  double mix_in_time;
  double mix_out_time;
  double vocal_probability;
  const double *downbeats;
  size_t downbeats_count;
  const double *phrase_boundaries;
  size_t phrase_boundaries_count;
  const double *vocal_activity_mask;
  size_t vocal_activity_mask_count;
  const bc_automix_energy_point *energy_curve;
  size_t energy_curve_count;
  const bc_automix_energy_point *low_energy_curve;
  size_t low_energy_curve_count;
  const bc_automix_cue_point *mix_in_candidates;
  size_t mix_in_candidates_count;
  const bc_automix_cue_point *mix_out_candidates;
  size_t mix_out_candidates_count;
} bc_automix_result;

/// Runs the whole-track DSP analysis over mono float PCM at `sample_rate` using zero-copy input.
/// Returns NULL when declined or allocation fails; free non-NULL results with `bc_automix_free_result`.
bc_automix_result *bc_automix_analyze(const float *samples,
                                      size_t count,
                                      double sample_rate,
                                      double duration_seconds);

/// Frees a `bc_automix_result` allocated by `bc_automix_analyze`. Safe to pass NULL.
void bc_automix_free_result(bc_automix_result *result);

/// Windowed-sinc conversion of mono float PCM from `input_rate` to
/// `output_rate`. Returns NULL (and 0 in `out_count`) when the input is empty
/// or either rate is not positive. Free with bc_automix_free.
float *bc_automix_resample(const float *samples,
                           size_t count,
                           double input_rate,
                           double output_rate,
                           size_t *out_count);

/// The Beat This! log-mel front end. Returns a flattened row-major
/// [frames][mels] buffer and the frame count in `out_frames`, or NULL when the
/// rate is not bc_automix_beat_spectrogram_sample_rate() or the input is
/// shorter than one padded frame. Free with bc_automix_free.
float *bc_automix_beat_spectrogram(const float *samples,
                                   size_t count,
                                   double sample_rate,
                                   size_t *out_frames);

size_t bc_automix_beat_spectrogram_mels(void);
double bc_automix_beat_spectrogram_sample_rate(void);
size_t bc_automix_beat_spectrogram_hop(void);

/// The open-unmix linear STFT magnitude front end over planar stereo.
/// Returns a flattened [channel][bin][frame] buffer and the frame count in
/// `out_frames`, or NULL when the rate is wrong, the channels differ in
/// length, or the input is shorter than one padded frame. Free with
/// bc_automix_free.
float *bc_automix_vocal_spectrogram(const float *left,
                                    const float *right,
                                    size_t count,
                                    double sample_rate,
                                    size_t *out_frames);

size_t bc_automix_vocal_spectrogram_bins(void);
double bc_automix_vocal_spectrogram_sample_rate(void);
size_t bc_automix_vocal_spectrogram_hop(void);
size_t bc_automix_vocal_spectrogram_fft_size(void);

/// Releases anything returned by the functions above. NULL is ignored.
void bc_automix_free(void *pointer);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // BITCHORD_AUTOMIX_ANALYZER_H
