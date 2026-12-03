#ifndef RANDOMZ_H
#define RANDOMZ_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RANDOMZ_VERSION "0.4.0"
#define RANDOMZ_DRBG_KEY_BYTES 32
#define RANDOMZ_MAX_EXACT_POSITION UINT64_C(9007199254740992)
#define RANDOMZ_MAX_EXACT_INTEGER INT64_C(9007199254740992)
#define RANDOMZ_FIXED_STRING_BYTES 4096
#define RANDOMZ_CURVE_MAX_SAMPLES 4096

typedef enum randomz_status {
	RANDOMZ_OK = 0,
	RANDOMZ_INVALID_ARGUMENT = 1,
	RANDOMZ_ENTROPY_ERROR = 2,
	RANDOMZ_POSITION_OVERFLOW = 3,
	RANDOMZ_BUFFER_TOO_SMALL = 4,
	RANDOMZ_NUMERIC_ERROR = 5,
	RANDOMZ_SAMPLING_EXHAUSTED = 6
} randomz_status;

typedef struct randomz_fixed {
	/* Canonical value: m * 2^(e-62). Nonzero |m| is in [2^62,2^63);
	 * zero is exactly {0,0}. Construct with parse/from_int, not literals. */
	int64_t m;
	int32_t e;
} randomz_fixed;

typedef enum randomz_distribution {
	RANDOMZ_DISTRIBUTION_NORMAL = 1,
	RANDOMZ_DISTRIBUTION_EXPONENTIAL = 2,
	RANDOMZ_DISTRIBUTION_POISSON = 3,
	RANDOMZ_DISTRIBUTION_LOG_NORMAL = 4,
	RANDOMZ_DISTRIBUTION_BETA = 5,
	RANDOMZ_DISTRIBUTION_GEOMETRIC = 6,
	RANDOMZ_DISTRIBUTION_GAMMA = 7,
	RANDOMZ_DISTRIBUTION_WEIBULL = 8,
	RANDOMZ_DISTRIBUTION_PARETO = 9,
	RANDOMZ_DISTRIBUTION_ZIPF = 10,
	RANDOMZ_DISTRIBUTION_BINOMIAL = 11,
	RANDOMZ_DISTRIBUTION_CAUCHY = 12,
	RANDOMZ_DISTRIBUTION_STUDENT_T = 13,
	RANDOMZ_DISTRIBUTION_EDGE_BIASED = 14,
	RANDOMZ_DISTRIBUTION_LOG_UNIFORM = 15
} randomz_distribution;

/* Caller-owned, trivially serializable, and sensitive when secretly seeded.
 * A state is not thread-safe; copying or forking clones its future stream. */
typedef struct randomz_drbg {
	uint8_t key[RANDOMZ_DRBG_KEY_BYTES];
	uint64_t position;
} randomz_drbg;

/* Return RANDOMZ_OK after filling exactly count bytes. Known randomz_status
 * failures are preserved by samplers; unknown nonzero values map to
 * RANDOMZ_ENTROPY_ERROR. */
typedef int (*randomz_fill_fn)(void *context, uint8_t *out, size_t count);

/* BLAKE3 KDF(seed_material) -> keyed empty-message XOF at byte position zero. */
int randomz_drbg_init(randomz_drbg *state,
	const uint8_t seed_material[RANDOMZ_DRBG_KEY_BYTES]);
/* Experimental library-only event stream: opaque namespace (1..255 bytes)
 * plus exactly 16 event bytes. Use big-endian encoding for a numeric ID.
 * Reopening an address intentionally replays from cursor zero. Invalid
 * parameters leave state unchanged. Addressing supplies no entropy. */
int randomz_experimental_event_drbg_init(randomz_drbg *state,
	const uint8_t seed_material[RANDOMZ_DRBG_KEY_BYTES],
	const uint8_t *namespace_bytes, size_t namespace_len, const uint8_t event_id[16]);
int randomz_drbg_set_state(randomz_drbg *state,
	const uint8_t key[RANDOMZ_DRBG_KEY_BYTES], uint64_t position);
int randomz_drbg_get_state(const randomz_drbg *state,
	uint8_t key[RANDOMZ_DRBG_KEY_BYTES], uint64_t *position);
/* Reposition an initialized DRBG without exposing or replacing its derived key. */
int randomz_drbg_seek(randomz_drbg *state, uint64_t position);
int randomz_drbg_fill(randomz_drbg *state, uint8_t *out, size_t count);
int randomz_drbg_u32(randomz_drbg *state, uint32_t *out);
int randomz_drbg_u64(randomz_drbg *state, uint64_t *out);
void randomz_drbg_zeroize(randomz_drbg *state);

/* Physical dice: 1..4096 rolls, sides >= 2. Modes 1/2 require 32 OS bytes;
 * 3/4 reject OS bytes and require >=256 nominal min-entropy bits. Modes 2/4
 * canonicalize unordered rolls. `seed` is unchanged on failure. Transcript
 * parsing may write partial caller scratch, which must be discarded on error. */
#define RANDOMZ_DICE_MAX_ROLLS 4096
int randomz_dice_min_bits(size_t rolls, uint32_t sides, bool sorted, uint32_t *out);
int randomz_dice_parse_transcript(const uint8_t *text, size_t length, uint32_t sides,
	uint32_t *rolls, size_t count);
int randomz_dice_seed(uint8_t mode, uint32_t sides, const uint32_t *rolls, size_t count,
	const uint8_t os[32], uint8_t seed[32], uint32_t *min_bits);

/* Optional small-draw acceleration. Storage is caller-owned and sensitive.
 * Treat fields as private: use buffered setters, not the unbuffered setters
 * on state. Serialize only get_state's key/position; cached bytes are derived.
 * A copied context clones the future stream. Zeroize the whole context. */
typedef struct randomz_buffered_drbg {
	randomz_drbg state;
	uint8_t cache[1024];
	uint64_t cache_start;
	uint64_t cache_len;
} randomz_buffered_drbg;
int randomz_buffered_drbg_init(randomz_buffered_drbg *state,
	const uint8_t seed_material[RANDOMZ_DRBG_KEY_BYTES]);
int randomz_buffered_drbg_set_state(randomz_buffered_drbg *state,
	const uint8_t key[RANDOMZ_DRBG_KEY_BYTES], uint64_t position);
int randomz_buffered_drbg_get_state(const randomz_buffered_drbg *state,
	uint8_t key[RANDOMZ_DRBG_KEY_BYTES], uint64_t *position);
int randomz_buffered_drbg_seek(randomz_buffered_drbg *state, uint64_t position);
int randomz_buffered_drbg_fill(randomz_buffered_drbg *state, uint8_t *out, size_t count);
void randomz_buffered_drbg_zeroize(randomz_buffered_drbg *state);

/* Pure samplers. The callback is the only byte source and must fill exactly. */
int randomz_range(randomz_fill_fn fill, void *context,
	int64_t start, int64_t end, int64_t *out);
int randomz_uniform(randomz_fill_fn fill, void *context, randomz_fixed *out);
/* Ordered endpoints within +/-2^53. Invalid bounds fail before source/output
 * mutation; out-of-range candidates are rejected, never endpoint-clamped. */
int randomz_normal_int(randomz_fill_fn fill, void *context,
	int64_t start, int64_t end, int64_t *out);
/* Weighted integer prefix v1; a zero-based index. Nonnegative weights must
 * sum to 1..2^53. No source call on error or when total is exactly one.
 * Optional reason: 1 negative, 2 overflow, 3 zero total. All failure outputs
 * except reason are unchanged. */
int randomz_weight_add(int64_t total, int64_t weight, int64_t *out);
int randomz_weighted_total(const int64_t *weights, size_t count, int64_t *total, uint8_t *reason);
int randomz_weighted_index(randomz_fill_fn fill, void *context, const int64_t *weights,
	size_t count, int64_t *index, uint8_t *reason);
/* Prepared fuzzing integer samplers. Do not mutate prepared plans. Both use
 * inclusive exact ranges; log-uniform requires strictly positive endpoints. */
#define RANDOMZ_EDGE_CAPACITY 320
typedef struct randomz_edge_plan {
	int64_t lo, hi;
	int64_t anchors[RANDOMZ_EDGE_CAPACITY];
	size_t count;
} randomz_edge_plan;
int randomz_edge_prepare(int64_t lo, int64_t hi, randomz_edge_plan *out);
int randomz_edge_biased(randomz_fill_fn, void *, const randomz_edge_plan *, int64_t *);
int randomz_log_uniform(randomz_fill_fn, void *, int64_t lo, int64_t hi, int64_t *);
/* Caller-buffer batching; O(count) expected work and O(1) workspace.
 * AUTO currently selects scalar arithmetic: AVX2 has no measured consistent
 * advantage for this Zig kernel. SIMD explicitly opts into AVX2 where supported
 * and falls back to scalar on other CPUs. SCALAR always keeps single-call math.
 * Bounds must satisfy -2^53 <= start <= end <= 2^53. Values and callback
 * request order match repeated randomz_normal_int calls.
 * On failure, *written names the completed prefix; the suffix is untouched.
 * The source includes consumption by the failing sample, as in scalar calls.
 * Invalid bounds/backend fail before source reads or sample writes, setting
 * *written to zero, including for count=0;
 * out may be NULL only for count=0.
 * written is required. All writable storage must be disjoint from the source.
 * No internal threads, allocation, retained samples, or extra entropy reads. */
typedef enum randomz_batch_mode {
	RANDOMZ_BATCH_AUTO = 0,
	RANDOMZ_BATCH_SCALAR = 1,
	RANDOMZ_BATCH_SIMD = 2
} randomz_batch_mode;
int randomz_normal_int_batch(randomz_fill_fn fill, void *context,
	int64_t start, int64_t end, int64_t *out, size_t count,
	size_t *written, randomz_batch_mode mode);
int randomz_normal(randomz_fill_fn fill, void *context,
	randomz_fixed mean, randomz_fixed stddev, randomz_fixed *out);
int randomz_exponential(randomz_fill_fn fill, void *context,
	randomz_fixed rate, randomz_fixed *out);
int randomz_poisson(randomz_fill_fn fill, void *context,
	randomz_fixed lambda, int64_t *out);
/* Failures before success, 0<p<=1. Writes one canonical UNSIGNED little-endian
 * BLIP integer, with no u32/u64 result limit. p=1 returns zero without reading.
 * Probability exponent is supported down to -1000000. Storage belongs to the
 * caller; small buffers return BUFFER_TOO_SMALL, never clamp or resample.
 * Output, written, and callback source/context storage must be disjoint.
 * After reads begin, an error may consume callback bytes and modify out;
 * written is zero unless the complete encoding succeeds. Invalid parameters
 * are rejected before any source/output mutation. Do not retry by resampling
 * a consumed entropy source. Retain/clone deterministic state when appropriate. */
int randomz_geometric(randomz_fill_fn fill, void *context,
	randomz_fixed probability, uint8_t *out, size_t capacity, size_t *written);
int randomz_log_normal(randomz_fill_fn fill, void *context,
	randomz_fixed mean, randomz_fixed stddev, randomz_fixed *out);
int randomz_beta(randomz_fill_fn fill, void *context,
	randomz_fixed alpha, randomz_fixed beta, randomz_fixed *out);
/* Shape/rate parameterization; both parameters must be in [2^-20, 2^21). */
int randomz_gamma(randomz_fill_fn fill, void *context,
	randomz_fixed shape, randomz_fixed rate, randomz_fixed *out);
/* Shape in [2^-3, 2^21), scale in [2^-20, 2^21); reads one four-byte word. */
int randomz_weibull(randomz_fill_fn fill, void *context,
	randomz_fixed shape, randomz_fixed scale, randomz_fixed *out);
/* Type I shape in [1, 2^21), scale in [2^-20, 2^21); reads one four-byte word. */
int randomz_pareto(randomz_fill_fn fill, void *context,
	randomz_fixed shape, randomz_fixed scale, randomz_fixed *out);

/* Reusable finite Zipf plan. The exponent is in [1/8,2] and ranks are
 * 1..2^20. Treat fields as private; initialize once, do not edit or serialize
 * them, and use separate callback state/output for each concurrent draw.
 * One rank returns 1 without reading. Output otherwise belongs to 1..ranks;
 * rejection may consume more bytes and errors do not roll the source back. */
typedef struct randomz_zipf_plan {
	randomz_fixed shape;
	uint32_t ranks;
	uint32_t count;
	int64_t ends[21];
} randomz_zipf_plan;
int randomz_zipf_prepare(randomz_fixed exponent, uint32_t ranks, randomz_zipf_plan *out);
int randomz_zipf(randomz_fill_fn fill, void *context, const randomz_zipf_plan *plan, int64_t *out);

/* Successes in 0..2^21 trials with probability in [0,1]. The trial count and
 * probability endpoints are exact and can return without drawing any bytes. */
int randomz_binomial(randomz_fill_fn fill, void *context,
	uint32_t trials, randomz_fixed probability, int64_t *out);
/* Location/scale Cauchy uses the same stream construction as Student-t(1).
 * Degrees in [1,2^21), scale in [2^-20,2^21); nonzero location exponent in
 * [-1000000,20]. Draws a standard normal first, then unit-rate gamma. */
int randomz_student_t(randomz_fill_fn fill, void *context,
	randomz_fixed degrees, randomz_fixed scale, randomz_fixed location, randomz_fixed *out);
int randomz_cauchy(randomz_fill_fn fill, void *context,
	randomz_fixed location, randomz_fixed scale, randomz_fixed *out);

/* Pure, entropy-free distribution curves for visualization. `first` and
 * `second` are mean/stddev (normal and log-normal), rate/zero
 * (exponential), lambda/zero (Poisson), probability/zero (geometric), or
 * alpha/beta (beta), shape/rate (Gamma), shape/scale (Weibull and Pareto), or
 * exponent/rank count (Zipf), trials/probability (Binomial), location/scale
 * (Cauchy), or degrees/scale (Student-t). Heights are
 * normalized to [0,65535]. Continuous curves write `capacity` samples;
 * Poisson, Zipf and Binomial write one sample per integer when that fits, otherwise a
 * capacity-wide compressed curve. The caller supplies all storage. */
int randomz_distribution_curve(randomz_distribution distribution,
	randomz_fixed first, randomz_fixed second,
	uint16_t *heights, size_t capacity, size_t *written,
	randomz_fixed *x_min, randomz_fixed *x_max);

/* Total public conversions for the internal integer-only numeric format. */
randomz_fixed randomz_fixed_from_int(int64_t value);
int randomz_fixed_to_int_trunc(randomz_fixed value, int64_t *out);
int randomz_fixed_to_int_round(randomz_fixed value, int64_t *out);
int randomz_fixed_parse(const char *text, size_t length, randomz_fixed *out);
/* Geometric-only decimal/scientific/2^N syntax, validated before replacement. */
int randomz_geometric_probability_parse(const char *text, size_t length, randomz_fixed *out);
/* Format exactly one canonical unsigned LE BLIP count as radix 10 or 16.
 * Disjoint input, scratch, output and length storage are caller-owned. Scratch
 * capacity >= input length (u32 limbs) and output capacity >= 3*input length
 * suffice; no terminator is appended. Static malformed inputs leave written
 * unchanged; other failures set written=0 and may alter scratch/output. */
int randomz_count_format(const uint8_t *input, size_t length, uint8_t radix,
    uint32_t *scratch, size_t scratch_capacity, char *out, size_t capacity, size_t *written);
int randomz_fixed_parse_int_safe(const char *text, size_t length, int64_t *out);
/* Writes an unterminated byte span and its length; capacity excludes no
 * implicit NUL. Callers that need a C string reserve and append one byte. */
int randomz_fixed_format(randomz_fixed value, size_t decimal_places,
	char *out, size_t capacity, size_t *written);

#ifdef __cplusplus
}
#endif

#endif
