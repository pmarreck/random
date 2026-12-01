/* WASI measurement adapter. Algorithm work goes through the real C ABI. */
#define _POSIX_C_SOURCE 200809L
#include "randomz.h"
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static int number(const char *text, uint32_t *out) {
	uint32_t value = 0;
	if (*text == '\0') return 0;
	for (; *text != '\0'; ++text) {
		if (*text < '0' || *text > '9') return 0;
		uint32_t digit = (uint32_t)(*text - '0');
		if (value > (UINT32_MAX - digit) / 10) return 0;
		value = 10 * value + digit;
	}
	*out = value;
	return 1;
}

static uint32_t mix(uint32_t hash, uint32_t word) {
	return ((hash << 5) | (hash >> 27)) ^ word;
}

static int fill(void *state, uint8_t *out, size_t count) {
	return randomz_buffered_drbg_fill(state, out, count);
}

static int clock_ns(uint64_t *out) {
	struct timespec stamp;
	if (clock_gettime(CLOCK_MONOTONIC, &stamp) != 0 || stamp.tv_sec < 0 ||
		stamp.tv_nsec < 0 || stamp.tv_nsec >= 1000000000) return 0;
	if ((uint64_t)stamp.tv_sec > (UINT64_MAX - (uint64_t)stamp.tv_nsec) / 1000000000) return 0;
	*out = (uint64_t)stamp.tv_sec * 1000000000 + (uint64_t)stamp.tv_nsec;
	return 1;
}

int main(int argc, char **argv) {
	uint32_t kind, size, repeats, seed;
	int timed = argc == 6 && strcmp(argv[5], "--time") == 0;
	if ((!timed && argc != 5) || !number(argv[1], &kind) || !number(argv[2], &size) ||
		!number(argv[3], &repeats) || !number(argv[4], &seed) ||
		(kind != 0 && kind != 3 && kind != 5 && kind != 8) ||
		size > 8192 || repeats == 0 || repeats > 1000000) return 2;
	uint8_t material[32] = {0};
	for (size_t i = 0; i < 4; ++i) material[31 - i] = (uint8_t)(seed >> (8 * i));
	randomz_buffered_drbg rng;
	if (randomz_buffered_drbg_init(&rng, material) != RANDOMZ_OK) return 1;
	const randomz_fixed zero = randomz_fixed_from_int(0), one = randomz_fixed_from_int(1);
	const randomz_fixed rate = randomz_fixed_from_int(4), shape = randomz_fixed_from_int(3);
	uint8_t bytes[8192];
	uint32_t hash = 0;
	uint64_t start = 0, stop;
	if (timed && !clock_ns(&start)) goto fail;
	for (uint32_t batch = 0; batch < repeats; ++batch) {
		if (kind == 0) {
			if (fill(&rng, bytes, size) != RANDOMZ_OK) goto fail;
			for (uint32_t i = 0; i < size; ++i) hash = mix(hash, bytes[i]);
			continue;
		}
		for (uint32_t i = 0; i < size; ++i) {
			randomz_fixed value;
			int status;
			switch (kind) {
				case 3: status = randomz_normal(fill, &rng, zero, one, &value); break;
				case 5: status = randomz_exponential(fill, &rng, rate, &value); break;
				default: status = randomz_beta(fill, &rng, one, shape, &value); break;
			}
			if (status != RANDOMZ_OK) goto fail;
			hash = mix(mix(mix(hash, (uint32_t)value.m), (uint32_t)((uint64_t)value.m >> 32)),
				(uint32_t)value.e);
		}
	}
	if (timed && (!clock_ns(&stop) || stop <= start ||
		fprintf(stderr, "%" PRIu64 "\n", stop - start) < 0)) goto fail;
	uint64_t position;
	uint8_t key[32]; /* The command's seed is public benchmark input. */
	if (randomz_buffered_drbg_get_state(&rng, key, &position) != RANDOMZ_OK) goto fail;
	randomz_buffered_drbg_zeroize(&rng);
	return printf("{\"hash\":%" PRIu32 ",\"position\":\"%" PRIu64 "\"}\n", hash, position) < 0;
fail:
	randomz_buffered_drbg_zeroize(&rng);
	return 1;
}
