#include "randomz.h"

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

_Static_assert(RANDOMZ_OK == 0, "status ABI drift");
_Static_assert(RANDOMZ_NUMERIC_ERROR == 5, "status ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_NORMAL == 1, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_BETA == 5, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_GAMMA == 7, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_WEIBULL == 8, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_PARETO == 9, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_ZIPF == 10, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_BINOMIAL == 11, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_CAUCHY == 12, "distribution ABI drift");
_Static_assert(RANDOMZ_DISTRIBUTION_STUDENT_T == 13, "distribution ABI drift");
_Static_assert(sizeof(randomz_zipf_plan) == 192, "prepared Zipf ABI drift");
_Static_assert(offsetof(randomz_zipf_plan, ends) == 24, "prepared Zipf weights ABI drift");
_Static_assert(sizeof(randomz_fixed) == 16, "randomz_fixed ABI drift");
_Static_assert(offsetof(randomz_fixed, m) == 0, "randomz_fixed.m ABI drift");
_Static_assert(offsetof(randomz_fixed, e) == 8, "randomz_fixed.e ABI drift");
_Static_assert(sizeof(randomz_drbg) == 40, "randomz_drbg ABI drift");
_Static_assert(offsetof(randomz_drbg, position) == 32, "randomz_drbg.position ABI drift");
_Static_assert(sizeof(randomz_buffered_drbg) == 1080, "buffered DRBG ABI drift");
_Static_assert(offsetof(randomz_buffered_drbg, state) == 0, "buffered state ABI drift");
_Static_assert(offsetof(randomz_buffered_drbg, cache) == 40, "buffered cache ABI drift");
_Static_assert(offsetof(randomz_buffered_drbg, cache_start) == 1064, "buffered start ABI drift");
_Static_assert(offsetof(randomz_buffered_drbg, cache_len) == 1072, "buffered length ABI drift");

#define CHECK(condition) do { \
	if (!(condition)) { \
		fprintf(stderr, "randomz ABI check failed at line %d: %s\n", __LINE__, #condition); \
		return 1; \
	} \
} while (0)

static int drbg_fill(void *context, uint8_t *out, size_t count)
{
	return randomz_drbg_fill((randomz_drbg *)context, out, count);
}

static int failed_fill(void *context, uint8_t *out, size_t count)
{
	(void)context;
	(void)out;
	(void)count;
	return 42;
}

static int zero_word(void *context, uint8_t *out, size_t count)
{
	size_t *calls = context;
	if (count != 4 || (*calls)++ != 0) return RANDOMZ_ENTROPY_ERROR;
	memset(out, 0, count);
	return RANDOMZ_OK;
}

int main(void)
{
	static const uint8_t expected_prefix[8] = {
		0x69, 0xdf, 0xe2, 0xe9, 0xb5, 0x79, 0xcf, 0x6d,
	};
	static const uint8_t expected_second[8] = {
		0xfe, 0x3d, 0x71, 0xb1, 0x10, 0x24, 0xdb, 0x6e,
	};
	uint8_t seed[32] = {0};
	seed[31] = 42;
	randomz_drbg state;
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	uint8_t bytes[8];
	CHECK(randomz_drbg_fill(&state, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, expected_prefix, sizeof(bytes)) == 0);
	CHECK(state.position == 8);

	uint8_t key[32];
	uint64_t position = 0;
	CHECK(randomz_drbg_get_state(&state, key, &position) == RANDOMZ_OK);
	CHECK(position == 8);
	randomz_drbg resumed;
	CHECK(randomz_drbg_set_state(&resumed, key, position) == RANDOMZ_OK);
	CHECK(randomz_drbg_fill(&resumed, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(resumed.position == 16);
	CHECK(randomz_drbg_set_state(&resumed, key, RANDOMZ_MAX_EXACT_POSITION + 1) ==
		RANDOMZ_POSITION_OVERFLOW);
	CHECK(randomz_drbg_seek(&state, 8) == RANDOMZ_OK);
	CHECK(randomz_drbg_fill(&state, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, expected_second, sizeof(bytes)) == 0);
	CHECK(randomz_drbg_seek(&state, RANDOMZ_MAX_EXACT_POSITION + 1) ==
		RANDOMZ_POSITION_OVERFLOW);
	CHECK(randomz_drbg_seek(NULL, 0) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_drbg_fill(&resumed, NULL, 0) == RANDOMZ_OK);
	CHECK(randomz_drbg_init(NULL, seed) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_drbg_get_state(&state, NULL, &position) == RANDOMZ_INVALID_ARGUMENT);

	/* Include the real public header: LuaJIT's cdefs alone cannot detect drift
	 * in these declarations. Reuse frozen vectors, not generated expectations. */
	randomz_buffered_drbg buffered;
	CHECK(randomz_buffered_drbg_init(&buffered, seed) == RANDOMZ_OK);
	CHECK(randomz_buffered_drbg_fill(&buffered, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, expected_prefix, sizeof(bytes)) == 0);
	CHECK(randomz_buffered_drbg_get_state(&buffered, key, &position) == RANDOMZ_OK);
	CHECK(position == 8);
	CHECK(randomz_buffered_drbg_set_state(&buffered, key, position) == RANDOMZ_OK);
	CHECK(randomz_buffered_drbg_fill(&buffered, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, expected_second, sizeof(bytes)) == 0);
	CHECK(randomz_buffered_drbg_seek(&buffered, 0) == RANDOMZ_OK);
	CHECK(randomz_buffered_drbg_fill(&buffered, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, expected_prefix, sizeof(bytes)) == 0);
	randomz_buffered_drbg_zeroize(&buffered);
	for (size_t i = 0; i < sizeof(buffered); ++i)
		CHECK(((const unsigned char *)&buffered)[i] == 0);

	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	uint32_t u32 = 0;
	CHECK(randomz_drbg_u32(&state, &u32) == RANDOMZ_OK);
	CHECK(u32 == UINT32_C(0x69dfe2e9));
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	uint64_t u64 = 0;
	CHECK(randomz_drbg_u64(&state, &u64) == RANDOMZ_OK);
	CHECK(u64 == UINT64_C(0x69dfe2e9b579cf6d));
	randomz_drbg_zeroize(&state);
	for (size_t i = 0; i < sizeof(state.key); ++i) CHECK(state.key[i] == 0);
	CHECK(state.position == 0);
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);

	int64_t integer = 0;
	CHECK(randomz_range(drbg_fill, &state, -17, 981, &integer) == RANDOMZ_OK);
	CHECK(randomz_range(NULL, NULL, 0, 1, &integer) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_range(failed_fill, NULL, 0, 1, &integer) == RANDOMZ_ENTROPY_ERROR);

	randomz_fixed zero = randomz_fixed_from_int(0);
	randomz_fixed one = randomz_fixed_from_int(1);
	randomz_fixed two = randomz_fixed_from_int(2);
	randomz_fixed three = randomz_fixed_from_int(3);
	randomz_fixed sampled;
	randomz_fixed binomial_p;
	CHECK(randomz_fixed_parse("0.27", 4, &binomial_p) == RANDOMZ_OK);
	CHECK(randomz_binomial(failed_fill, NULL, 625, zero, &integer) == RANDOMZ_OK && integer == 0);
	CHECK(randomz_binomial(failed_fill, NULL, 625, one, &integer) == RANDOMZ_OK && integer == 625);
	CHECK(randomz_binomial(failed_fill, NULL, 2097153, one, &integer) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_drbg_seek(&state, 0) == RANDOMZ_OK);
	CHECK(randomz_binomial(drbg_fill, &state, 625, binomial_p, &integer) == RANDOMZ_OK && integer == 181);
	CHECK(randomz_drbg_seek(&state, 0) == RANDOMZ_OK);
	CHECK(randomz_student_t(drbg_fill, &state, one, one, zero, &sampled) == RANDOMZ_OK);
	randomz_fixed cauchy;
	CHECK(randomz_drbg_seek(&state, 0) == RANDOMZ_OK);
	CHECK(randomz_cauchy(drbg_fill, &state, zero, one, &cauchy) == RANDOMZ_OK);
	CHECK(sampled.m == cauchy.m && sampled.e == cauchy.e);
	CHECK(randomz_drbg_seek(&state, 0) == RANDOMZ_OK);
	CHECK(randomz_fixed_to_int_trunc(two, &integer) == RANDOMZ_OK && integer == 2);
	CHECK(randomz_fixed_to_int_round(two, &integer) == RANDOMZ_OK && integer == 2);
	randomz_fixed invalid_fixed = {1, 0};
	CHECK(randomz_fixed_to_int_trunc(invalid_fixed, &integer) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_fixed_to_int_round(two, NULL) == RANDOMZ_INVALID_ARGUMENT);

	randomz_fixed parsed;
	CHECK(randomz_fixed_parse("-7.25", 5, &parsed) == RANDOMZ_OK);
	CHECK(randomz_fixed_parse("no", 2, &parsed) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_fixed_parse_int_safe("42", 2, &integer) == RANDOMZ_OK && integer == 42);
	char rendered[64];
	size_t written = 0;
	CHECK(randomz_fixed_format(two, 6, rendered, sizeof(rendered), &written) == RANDOMZ_OK);
	CHECK(written == 8 && memcmp(rendered, "2.000000", 8) == 0);
	CHECK(randomz_fixed_format(two, 6, rendered, 2, &written) == RANDOMZ_BUFFER_TOO_SMALL);
	uint16_t curve[64];
	size_t curve_count = 0;
	randomz_fixed x_min;
	randomz_fixed x_max;
	CHECK(randomz_distribution_curve(RANDOMZ_DISTRIBUTION_EXPONENTIAL,
		two, zero, curve, 64, &curve_count, &x_min, &x_max) == RANDOMZ_OK);
	CHECK(curve_count == 64 && curve[0] == UINT16_MAX && curve[63] < curve[0]);
	CHECK(randomz_fixed_to_int_trunc(x_min, &integer) == RANDOMZ_OK && integer == 0);
	CHECK(randomz_fixed_to_int_trunc(x_max, &integer) == RANDOMZ_OK && integer == 3);
	CHECK(randomz_distribution_curve(RANDOMZ_DISTRIBUTION_POISSON,
		one, zero, curve, 64, &curve_count, &x_min, &x_max) == RANDOMZ_OK);
	CHECK(curve_count == 9 && curve[0] == UINT16_MAX && curve[1] == UINT16_MAX);
	CHECK(randomz_distribution_curve(RANDOMZ_DISTRIBUTION_BETA,
		one, three, curve, 64, &curve_count, &x_min, &x_max) == RANDOMZ_OK);
	CHECK(curve_count == 64 && curve[0] > curve[63]);
	CHECK(randomz_distribution_curve(RANDOMZ_DISTRIBUTION_NORMAL,
		zero, one, curve, 1, &curve_count, &x_min, &x_max) == RANDOMZ_INVALID_ARGUMENT);
	randomz_fixed huge;
	CHECK(randomz_fixed_parse("1500000000", 10, &huge) == RANDOMZ_OK);
	CHECK(randomz_log_normal(drbg_fill, &state, huge, one, &sampled) == RANDOMZ_NUMERIC_ERROR);
	CHECK(randomz_log_normal(drbg_fill, &state, invalid_fixed, one, &sampled) ==
		RANDOMZ_INVALID_ARGUMENT);

	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	CHECK(randomz_uniform(drbg_fill, &state, &sampled) == RANDOMZ_OK);
	CHECK(randomz_normal_int(drbg_fill, &state, -18, 0, &integer) == RANDOMZ_OK);
	int64_t normal_batch[5];
	CHECK(randomz_normal_int_batch(drbg_fill, &state, -18, 0,
		normal_batch, 5, &written, RANDOMZ_BATCH_AUTO) == RANDOMZ_OK && written == 5);
	CHECK(randomz_normal_int_batch(drbg_fill, &state, -18, 0,
		normal_batch, 5, &written, RANDOMZ_BATCH_SCALAR) == RANDOMZ_OK && written == 5);
	CHECK(randomz_normal(drbg_fill, &state, zero, one, &sampled) == RANDOMZ_OK);
	CHECK(randomz_exponential(drbg_fill, &state, one, &sampled) == RANDOMZ_OK);
	CHECK(randomz_poisson(drbg_fill, &state, two, &integer) == RANDOMZ_OK);
	CHECK(randomz_log_normal(drbg_fill, &state, zero, one, &sampled) == RANDOMZ_OK);
	CHECK(randomz_beta(drbg_fill, &state, two, three, &sampled) == RANDOMZ_OK);
	CHECK(randomz_normal(drbg_fill, &state, zero, zero, &sampled) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_uniform(failed_fill, NULL, &sampled) == RANDOMZ_ENTROPY_ERROR);

	randomz_fixed half = {INT64_C(4611686018427387904), -1};
	randomz_fixed gamma_rate = {INT64_C(5764607523034234880), 1};
	randomz_fixed too_small = {INT64_C(4611686018427387904), -21};
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	sampled = three;
	CHECK(randomz_gamma(drbg_fill, &state, half, zero, &sampled) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_gamma(drbg_fill, &state, too_small, one, &sampled) == RANDOMZ_NUMERIC_ERROR);
	CHECK(state.position == 0 && sampled.m == three.m && sampled.e == three.e);
	CHECK(randomz_gamma(drbg_fill, &state, half, gamma_rate, &sampled) == RANDOMZ_OK);
	CHECK(state.position == 16 && sampled.m == INT64_C(4707126315324751407) && sampled.e == -5);
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	CHECK(randomz_weibull(drbg_fill, &state, two, zero, &sampled) == RANDOMZ_INVALID_ARGUMENT);
	CHECK(randomz_weibull(drbg_fill, &state, too_small, one, &sampled) == RANDOMZ_NUMERIC_ERROR);
	CHECK(state.position == 0 && sampled.m == INT64_C(4707126315324751407) && sampled.e == -5);
	CHECK(randomz_weibull(drbg_fill, &state, two, three, &sampled) == RANDOMZ_OK);
	CHECK(state.position == 4 && sampled.m == INT64_C(6499983862804017580) && sampled.e == 1);
	size_t calls = 0;
	CHECK(randomz_weibull(zero_word, &calls, one, one, &sampled) == RANDOMZ_OK);
	CHECK(calls == 1 && sampled.m > 0 && sampled.e == 4); /* -ln(2^-32) lies in [16,32). */

	const uint8_t ns[] = {'a', 'b', 0, 'c'};
	uint8_t event[16] = {0};
	event[15] = 1;
	CHECK(randomz_experimental_event_drbg_init(&state, seed, ns, sizeof(ns), event) == RANDOMZ_OK);
	CHECK(randomz_drbg_fill(&state, bytes, sizeof(bytes)) == RANDOMZ_OK);
	CHECK(memcmp(bytes, (const uint8_t[]){0xc3, 0x12, 0xce, 0x72, 0xb3, 0x0b, 0x87, 0x50}, sizeof(bytes)) == 0);
	const uint8_t transcript[] = "5 1 20 20 3\n";
	uint32_t faces[5], nominal;
	CHECK(randomz_dice_min_bits(5, 20, true, &nominal) == RANDOMZ_OK && nominal == 14);
	CHECK(randomz_dice_parse_transcript(transcript, sizeof(transcript) - 1, 20, faces, 5) == RANDOMZ_OK);
	const uint8_t os_bytes[32] = {0};
	uint8_t derived[32];
	CHECK(randomz_dice_seed(1, 20, faces, 5, os_bytes, derived, &nominal) == RANDOMZ_OK && nominal == 21);
	CHECK(memcmp(derived, (const uint8_t[]){0x40, 0xa8, 0x01, 0x48, 0xce, 0xe9, 0x8f, 0xc3}, 8) == 0);
	const int64_t weights[] = {0, 7, 0, 3};
	int64_t choice = -1, weight_sum = -1;
	uint8_t reason = 0;
	CHECK(randomz_weight_add(7, 3, &weight_sum) == RANDOMZ_OK && weight_sum == 10);
	CHECK(randomz_weighted_total(weights, 4, &weight_sum, &reason) == RANDOMZ_OK && weight_sum == 10);
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	CHECK(randomz_weighted_index(drbg_fill, &state, weights, 4, &choice, &reason) == RANDOMZ_OK);
	CHECK(choice == 3 && state.position == 4);
	randomz_edge_plan edges;
	CHECK(randomz_edge_prepare(-10, 10, &edges) == RANDOMZ_OK && edges.count == 19);
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	CHECK(randomz_edge_biased(drbg_fill, &state, &edges, &choice) == RANDOMZ_OK && choice == -1 && state.position == 8);
	CHECK(randomz_drbg_init(&state, seed) == RANDOMZ_OK);
	CHECK(randomz_log_uniform(drbg_fill, &state, 1, 1024, &choice) == RANDOMZ_OK && choice == 1 && state.position > 0);

	puts("randomz C ABI conformance PASSED: layout + every public symbol");
	return 0;
}
