#define _GNU_SOURCE
#if (defined(__sun) || defined(__illumos__)) && !defined(__EXTENSIONS__)
/* SunOS headers otherwise hide POSIX declarations in strict C11 mode. */
#define __EXTENSIONS__ 1
#endif

#include "randomz.h"
#include "distribution_view.h"
#include "entropy_backend.h"
#include "state_json.h"

#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include "build_platform.h"

#if RANDOMZ_ENTROPY_BACKEND_BCRYPT
#include <windows.h>
#include <bcrypt.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#else
#if RANDOMZ_ENTROPY_BACKEND_GETRANDOM
#include <sys/random.h>
#endif
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

#define MAX_EXACT_INTEGER INT64_C(9007199254740992)
#define DEFAULT_FRACTION_DIGITS 18
#define MAX_FRACTION_DIGITS 18
#define STREAM_CHUNK 65536
#define SAMPLED_STREAM_CHUNK 96

/* The same I/O frontend can dogfood a different core without changing its
 * grammar, formatting, terminal behavior or Bash acceptance expectations. */
#ifndef RANDOM_CLI_NAME
#define RANDOM_CLI_NAME "randomz"
#define RANDOM_CLI_NORMAL_NAME "nrandomz"
#define RANDOM_CLI_DETERMINISTIC_NAME "drandomz"
#define RANDOM_CLI_SEED_ENV "DRANDOMZ_SEED"
#define RANDOM_CLI_SEED_HELP "  DRANDOMZ_SEED     "
#define RANDOM_CLI_KIND "zig"
#define RANDOM_CLI_DICE 1
#include "dice_cli.h"
#endif
#ifndef RANDOM_CLI_DICE
#define RANDOM_CLI_DICE 0
#endif
#ifndef RANDOM_CLI_CORE_SELECTION
#define RANDOM_CLI_CORE_SELECTION 0
#endif
#ifndef random_cli_weight_add
#define random_cli_weight_add randomz_weight_add
#define random_cli_weighted_total randomz_weighted_total
#define random_cli_weighted_index randomz_weighted_index
#endif

/* Distinct from failure: do not emit success metadata after consumer closure. */
enum { OUTPUT_CLOSED = 2 };

typedef enum distribution {
	DIST_UNIFORM,
	DIST_NORMAL,
	DIST_EXPONENTIAL,
	DIST_POISSON,
	DIST_GEOMETRIC,
	DIST_LOG_NORMAL,
	DIST_BETA,
	DIST_GAMMA,
	DIST_WEIBULL,
	DIST_PARETO,
	DIST_ZIPF,
	DIST_BINOMIAL,
	DIST_CAUCHY,
	DIST_STUDENT_T,
	DIST_EDGE_BIASED,
	DIST_LOG_UNIFORM
} distribution;

static bool fuzz_distribution(distribution dist)
{
	return dist == DIST_EDGE_BIASED || dist == DIST_LOG_UNIFORM;
}

static bool range_distribution(distribution dist)
{
	return dist == DIST_UNIFORM || dist == DIST_NORMAL || fuzz_distribution(dist);
}

typedef enum chart_renderer {
	CHART_UTF8,
	CHART_KITTY,
	CHART_SIXEL
} chart_renderer;

typedef enum terminal_kind {
	TERMINAL_UNKNOWN,
	TERMINAL_KITTY,
	TERMINAL_WEZTERM
} terminal_kind;

#include "distribution_charts.inc"

typedef struct options {
	bool deterministic;
	bool force_true_random;
	distribution dist;
	int dist_count;
	bool binary_output;
	bool hex_output;
	bool base64_output;
	bool choose;
	bool shuffle;
	bool weighted;
	bool no_wait;
	bool chart_renderer_flag;
	bool view;
	bool generation_option_seen;
	bool dist_cli;
	bool delimiter_set;
	bool encoding_set;
	bool precision_set;
	size_t precision;
	const char *delimiter;
	const char *random_source;
#if RANDOM_CLI_DICE
	uint32_t dice_rolls, dice_sides, dice_bits;
	bool dice_only, dice_unordered;
	const char *dice_source;
#endif
	bool count_set;
	bool stream;
	bool unbounded;
	int64_t count;
	bool seed_set;
	uint8_t seed[32];
	bool state_set;
	bool state_from_stdin;
	bool state_stdout;
	const char *state_text;
	char *state_owned_text;
	uint64_t state_position;
	state_json_value *state_root;
	bool start_set;
	bool end_set;
	int64_t start;
	int64_t end;
	bool mean_set;
	bool stddev_set;
	bool rate_set;
	bool scale_set;
	bool lambda_set;
	bool probability_set;
	bool alpha_set;
	bool beta_set;
	bool shape_set;
	bool ranks_set;
	bool trials_set;
	bool location_set;
	uint32_t ranks;
	randomz_edge_plan edge_plan;
	uint32_t trials;
	randomz_zipf_plan zipf_plan;
	randomz_fixed mean;
	randomz_fixed stddev;
	randomz_fixed rate;
	randomz_fixed scale;
	randomz_fixed lambda;
	randomz_fixed probability;
	randomz_fixed alpha;
	randomz_fixed beta;
	randomz_fixed shape;
	randomz_fixed location;
	const char *mean_text;
	const char *stddev_text;
	const char *rate_text;
	const char *scale_text;
	const char *lambda_text;
	const char *probability_text;
	const char *alpha_text;
	const char *beta_text;
	const char *shape_text;
	const char *location_text;
} options;

typedef struct entropy_source {
	FILE *file;
	bool explicit_file;
	bool no_wait;
	char error[256];
} entropy_source;

typedef struct rng_source {
	randomz_fill_fn fill;
	void *context;
} rng_source;

typedef struct generated_value {
	bool is_fixed;
	int64_t integer;
	randomz_fixed fixed;
} generated_value;

typedef struct item_span {
	char *data;
	size_t length;
} item_span;

typedef struct item_list {
	item_span *items;
	size_t count;
	char *storage;
	size_t storage_length;
} item_list;

static const char *program_name = RANDOM_CLI_NAME;
static const char *program_path = RANDOM_CLI_NAME;
static entropy_source *active_entropy;
static bool default_range_notice;
static const char *debug_warning;
static const char json_type_error_marker;

static void print_error(const char *message)
{
	fputs("{\"sv\":3,\"rv\":\"" RANDOMZ_VERSION
		"\",\"error\":{\"code\":\"usage\",\"message\":", stderr);
	state_json_write_string(stderr, message);
	fputs("},\"notices\":[],\"warnings\":[]}\n", stderr);
}

static void print_errorf(const char *format, ...)
{
	char message[4096];
	va_list arguments;
	va_start(arguments, format);
	vsnprintf(message, sizeof(message), format, arguments);
	va_end(arguments);
	print_error(message);
}

static int parse_fixed_arg(const char *text, randomz_fixed *out)
{
	return randomz_fixed_parse(text, strlen(text), out);
}

static int parse_probability_arg(const char *text, randomz_fixed *out)
{
	randomz_fixed zero;
	/* The geometric API intentionally excludes zero; binomial permits it.
	 * Distribution-dependent rejection happens after all flags are known. */
	if (parse_fixed_arg(text, &zero) == RANDOMZ_OK && zero.m == 0) {
		*out = zero;
		return RANDOMZ_OK;
	}
	return randomz_geometric_probability_parse(text, strlen(text), out);
}

static int parse_safe_int(const char *text, int64_t *out)
{
	return randomz_fixed_parse_int_safe(text, strlen(text), out);
}

static int parse_range_part(const char *text, size_t length, int64_t *out)
{
	if (length == 0) return RANDOMZ_INVALID_ARGUMENT;
	return randomz_fixed_parse_int_safe(text, length, out);
}

static int parse_range_literal(const char *text, int64_t *start, int64_t *end,
	bool *exclusive)
{
	if (text[0] == 'd') {
		if (parse_range_part(text + 1, strlen(text + 1), end) != RANDOMZ_OK || *end < 1)
			return RANDOMZ_INVALID_ARGUMENT;
		*start = 1;
		*exclusive = false;
		return RANDOMZ_OK;
	}
	const char *separator = strstr(text, "...");
	size_t separator_length = 3;
	*exclusive = separator != NULL;
	if (separator == NULL) {
		separator = strstr(text, "..");
		separator_length = 2;
	}
	if (separator == NULL) {
		const char *search = text + ((*text == '+' || *text == '-') ? 1 : 0);
		separator = strchr(search, '-');
		separator_length = 1;
		*exclusive = false;
	}
	if (separator == NULL) return RANDOMZ_INVALID_ARGUMENT;
	size_t first_length = (size_t)(separator - text);
	const char *last = separator + separator_length;
	if (parse_range_part(text, first_length, start) != RANDOMZ_OK ||
		parse_range_part(last, strlen(last), end) != RANDOMZ_OK)
		return RANDOMZ_INVALID_ARGUMENT;
	return RANDOMZ_OK;
}

static const char *base_name(const char *path)
{
	const char *slash = strrchr(path, '/');
	const char *backslash = strrchr(path, '\\');
	const char *last = slash;
	if (backslash != NULL && (last == NULL || backslash > last)) last = backslash;
	return last == NULL ? path : last + 1;
}

static bool normal_invocation(const char *name)
{
	size_t length = strlen(name);
	if (length > 4 && name[length - 4] == '.' &&
		(name[length - 3] == 'e' || name[length - 3] == 'E') &&
		(name[length - 2] == 'x' || name[length - 2] == 'X') &&
		(name[length - 1] == 'e' || name[length - 1] == 'E')) length -= 4;
	return (length == 7 && strncmp(name, "nrandom", length) == 0) ||
		(length == strlen(RANDOM_CLI_NORMAL_NAME) &&
			strncmp(name, RANDOM_CLI_NORMAL_NAME, length) == 0);
}

static bool deterministic_invocation(const char *name)
{
	size_t length = strlen(name);
	if (length > 4 && name[length - 4] == '.' &&
		(name[length - 3] == 'e' || name[length - 3] == 'E') &&
		(name[length - 2] == 'x' || name[length - 2] == 'X') &&
		(name[length - 1] == 'e' || name[length - 1] == 'E')) length -= 4;
	return (length == 7 && strncmp(name, "drandom", length) == 0) ||
		(length == strlen(RANDOM_CLI_DETERMINISTIC_NAME) &&
			strncmp(name, RANDOM_CLI_DETERMINISTIC_NAME, length) == 0);
}

static const char *platform_name(void)
{
#if defined(_WIN32)
	return "Windows";
#elif defined(__APPLE__)
	return "OSX";
#elif defined(__linux__)
	return "Linux";
#elif defined(__DragonFly__)
	return "DragonFlyBSD";
#elif defined(__FreeBSD__)
	return "FreeBSD";
#elif defined(__NetBSD__)
	return "NetBSD";
#elif defined(__OpenBSD__)
	return "OpenBSD";
#elif defined(__sun) || defined(__illumos__)
	return "Solaris/illumos";
#else
	return "Unknown";
#endif
}

static const char *architecture_name(void)
{
#if defined(__aarch64__) || defined(_M_ARM64)
	return "arm64";
#elif defined(__x86_64__) || defined(_M_X64)
	return "x64";
#elif defined(__i386__) || defined(_M_IX86)
	return "x86";
#else
	return "unknown";
#endif
}

static void print_about(void)
{
	const char *description;
	if (normal_invocation(program_name)) {
		description = "CSPRNG for normal variates with OS entropy or cross-platform-identical deterministic streams";
	} else if (deterministic_invocation(program_name)) {
		description = "Cross-platform-identical deterministic CSPRNG using a seeded BLAKE3 keyed XOF";
	} else {
		description = "CSPRNG with OS entropy, cross-platform-identical deterministic streams, and alternate distributions";
	}
	printf("%s v%s (%s/%s): %s; %s\n", program_name, RANDOMZ_VERSION,
		platform_name(), architecture_name(), description, RANDOM_BUILD_ID);
}

static bool equals_case_insensitive(const char *left, const char *right)
{
	if (left == NULL || right == NULL) return false;
	while (*left != '\0' && *right != '\0') {
		if (tolower((unsigned char)*left) != tolower((unsigned char)*right)) return false;
		left++;
		right++;
	}
	return *left == '\0' && *right == '\0';
}

static terminal_kind terminal_program_kind(const char *value)
{
	if (equals_case_insensitive(value, "WezTerm")) return TERMINAL_WEZTERM;
	if (equals_case_insensitive(value, "ghostty") ||
		equals_case_insensitive(value, "kitty")) return TERMINAL_KITTY;
	return TERMINAL_UNKNOWN;
}

static bool environment_present(const char *name)
{
	const char *value = getenv(name);
	return value != NULL && *value != '\0';
}

static terminal_kind detected_terminal_kind(void)
{
	const char *term = getenv("TERM");
	if (environment_present("WEZTERM_PANE") || environment_present("WEZTERM_EXECUTABLE"))
		return TERMINAL_WEZTERM;
	if ((term != NULL && strcmp(term, "xterm-kitty") == 0) ||
		environment_present("KITTY_WINDOW_ID") || environment_present("GHOSTTY_RESOURCES_DIR"))
		return TERMINAL_KITTY;
	terminal_kind direct = terminal_program_kind(getenv("TERM_PROGRAM"));
	if (direct != TERMINAL_UNKNOWN) return direct;
	return TERMINAL_UNKNOWN;
}

static bool stdout_is_tty(void)
{
#if defined(_WIN32)
	return _isatty(_fileno(stdout)) == 1;
#else
	return isatty(fileno(stdout)) == 1;
#endif
}

static bool chart_renderer_for_help(int argc, char **argv, chart_renderer *out)
{
	bool flag_seen = false;
	for (int i = 1; i < argc; ++i) {
		if (strcmp(argv[i], "--kitty") == 0) { *out = CHART_KITTY; flag_seen = true; }
		else if (strcmp(argv[i], "--sixel") == 0) { *out = CHART_SIXEL; flag_seen = true; }
		else if (strcmp(argv[i], "--utf8") == 0 ||
			strcmp(argv[i], "--utf8-graphics") == 0) {
			*out = CHART_UTF8; flag_seen = true;
		}
	}
	if (flag_seen) return true;
	const char *requested = getenv("RANDOMZ_CHART_TYPE");
	if (requested != NULL && *requested != '\0') {
		if (equals_case_insensitive(requested, "utf8")) *out = CHART_UTF8;
		else if (equals_case_insensitive(requested, "kitty")) *out = CHART_KITTY;
		else if (equals_case_insensitive(requested, "sixel")) *out = CHART_SIXEL;
		else {
			print_error("RANDOMZ_CHART_TYPE must be utf8, kitty, or sixel");
			return false;
		}
		return true;
	}
	if (!stdout_is_tty()) { *out = CHART_UTF8; return true; }
	/* Image placements are not reliably attached to tmux scrollback. Explicit
	 * flags still bypass this automatic, conservative fallback. */
	if (environment_present("TMUX")) { *out = CHART_UTF8; return true; }
	terminal_kind terminal = detected_terminal_kind();
	if (terminal == TERMINAL_WEZTERM) {
		*out = CHART_SIXEL;
	} else if (terminal == TERMINAL_KITTY) {
		*out = CHART_KITTY;
	} else {
		*out = CHART_UTF8;
	}
	return true;
}

static const distribution_chart *chart_for_distribution(distribution dist)
{
	for (size_t i = 0; i < sizeof(distribution_charts) / sizeof(distribution_charts[0]); ++i) {
		if (distribution_charts[i].dist == dist) return &distribution_charts[i];
	}
	return NULL;
}

static void write_kitty_sequence(const char *control, const char *payload, size_t length,
	bool tmux)
{
	if (tmux) fputs("\033Ptmux;\033\033_G", stdout);
	else fputs("\033_G", stdout);
	fputs(control, stdout);
	fputc(';', stdout);
	(void)fwrite(payload, 1, length, stdout);
	if (tmux) fputs("\033\033\\\033\\", stdout);
	else fputs("\033\\", stdout);
}

static void print_distribution_help(distribution dist, chart_renderer renderer)
{
	const distribution_chart *chart = chart_for_distribution(dist);
	if (chart == NULL) return;
	printf("\nDistribution: %s\n%s\n\n", chart->title, chart->parameters);
	if (renderer == CHART_KITTY) {
		size_t length = strlen(chart->png_base64);
		bool tmux = environment_present("TMUX");
		for (size_t offset = 0; offset < length; offset += 4096) {
			size_t count = length - offset > 4096 ? 4096 : length - offset;
			bool final = offset + count == length;
			char control[64];
			if (offset == 0) {
				(void)snprintf(control, sizeof(control),
					"a=T,f=100,t=d,c=56,r=12,C=1,q=2,m=%d", final ? 0 : 1);
			} else {
				(void)snprintf(control, sizeof(control), "m=%d", final ? 0 : 1);
			}
			write_kitty_sequence(control, chart->png_base64 + offset, count, tmux);
		}
		for (int row = 0; row < 12; ++row) fputs("\r\n", stdout);
	} else if (renderer == CHART_SIXEL) {
		/* tmux 3.4+ parses Sixel DCS natively when built with Sixel support. */
		fputs("\033" "7\033P0;1;0q", stdout);
		fputs(chart->sixel_data, stdout);
		fputs("\033\\\033" "8", stdout);
		for (int row = 0; row < 12; ++row) fputs("\r\n", stdout);
	} else {
		fputs(chart->fallback, stdout);
	}
	puts(chart->axis);
}

static void print_help(distribution dist, chart_renderer renderer)
{
	printf("Usage: %s [options] [dN|M-N|M..N|M...N]\n", program_name);
	printf("       echo 'items' | %s --choose\n", program_name);
	printf("       echo 'items' | %s --shuffle\n", program_name);
	puts("");
	puts("Cryptographically secure random generator with alternate distributions.");
	puts("Seeded mode provides cross-platform-identical deterministic streams.");
	puts("True-random mode uses fresh OS CSPRNG entropy; deterministic mode uses");
	puts("a seeded BLAKE3 keyed XOF. A public seed is reproducible, not secret.");
	puts("A positional dN rolls an N-sided die by selecting uniformly from 1..N.");
	puts("Physical dice seeding (random, randomz, randomr): --dice MdN mixes OS bytes;");
	puts("--dice-only MdN requires 256 nominal bits. See README for transcript options.");
	puts("");
	puts("Distribution charts:");
	puts("  Add --help to a distribution for its default chart.");
	puts("  Use --view to plot your parameters without generating samples.");
	puts("  Charts choose a terminal format automatically; override it with");
	puts("  --utf8 (or --utf8-graphics), --kitty, or --sixel.");
	puts("  Examples:");
	printf("    %s --exponential --help\n", program_name);
	printf("    %s --exponential --rate 4 --view --utf8\n", program_name);
	printf("    %s --beta 3 --alpha 1 --view\n", program_name);
	puts("");
	puts("Distributions (mutually exclusive):");
	puts("  (default)           Uniform distribution");
	puts("  -n, --normalized    Normal (Gaussian) via Ziggurat");
	puts("      --exponential   Exponential distribution (use --rate)");
	puts("      --poisson       Poisson distribution (use --lambda or --mean)");
	puts("      --geometric     Failures before success; default probability 0.5");
	puts("      --log-normal    Log-normal distribution");
	puts("      --beta[=B]      Beta distribution; optional B replaces default beta 2");
	puts("      --gamma[=K]     Gamma distribution; default shape 2, rate 1");
	puts("      --weibull[=K]   Weibull distribution; default shape 2, scale 1");
	puts("      --pareto[=K]    Pareto distribution; default shape 2, scale 1");
	puts("      --zipf[=S]      Finite Zipf distribution; default exponent 1, ranks 1000");
	puts("      --edge-biased   Integers biased toward bounds, zero and power-of-two edges");
	puts("      --log-uniform   Positive integers weighted by reciprocal size");
	puts("      --binomial[=N]  Binomial successes; default trials 10, probability 0.5");
	puts("      --cauchy        Cauchy distribution; default location 0, scale 1");
	puts("      --student-t[=D] Student-t distribution; default degrees 5, scale 1");
	puts("");
	puts("Stdin operations:");
	puts("      --choose        Pick one random item from stdin");
	puts("      --shuffle       Shuffle all items from stdin");
	puts("      --weighted      Pick from weighted stdin (format: value:weight)");
	puts("");
	puts("Options:");
	puts("  -a, --about         Show a short description");
	puts("  -b, --binaryoutput  Output binary bytes");
	puts("  -c, --count N       Output N numbers/bytes (default: 1; -b keeps streaming)");
	puts("      --stream        Keep streaming; an explicit --count supplies a finite cap");
	puts("  -d, --deterministic Use the cross-platform-identical BLAKE3 keyed XOF");
	puts("      --true-random   Force fresh OS/source CSPRNG entropy; ignore " RANDOM_CLI_SEED_ENV);
	puts("      --delimiter S   Set delimiter; empty means individual input bytes");
	puts("      --precision N   Truncate fractional output to 0..18 places (default: 18)");
	puts("      --truncate N    Alias for --precision");
	puts("  -h, --help          Show this help message");
	puts("      --hex           Output as hexadecimal");
	puts("      --base64        Output as base64 (for binary)");
	puts("      --seed N|0xHEX  Set unsigned 256-bit integer seed (implies -d)");
	puts("      --state [JSON|-] Resume from JSON; omitted value or '-' reads stdin");
	puts("      --resume [JSON|-] Alias for --state");
	puts("      --state-stdout  Append resumable state as the final stdout line");
	puts("      --random-source PATH  Read entropy from PATH instead of the OS");
	puts("      --no-wait       Use nonblocking getrandom; fail if the pool is not ready");
	puts("      --mean M        Set mean for normal/log-normal; Poisson lambda alias");
	puts("      --stddev S      Set stddev for normal/log-normal");
	puts("      --rate R        Set exponential or Gamma rate");
	puts("      --scale S       Set Weibull, Pareto, Cauchy, or Student-t scale");
	puts("      --location L    Set the Cauchy location");
	puts("      --ranks N       Set the number of ranks for finite Zipf");
	puts("      --lambda L      Set Poisson lambda (clearer alias for --mean)");
	puts("      --probability P Set geometric or binomial success probability; accepts 1e-20 or 2^-100");
	puts("      --alpha A       Set alpha for beta distribution");
	puts("      --test          Run the test suite");
	puts("");
	puts("Symlink behavior:");
	puts("  '" RANDOM_CLI_NORMAL_NAME "' -> implies --normalized");
	puts("  '" RANDOM_CLI_DETERMINISTIC_NAME "' -> implies --deterministic");
	puts("");
	puts("Environment variables:");
	puts(RANDOM_CLI_SEED_HELP "Unsigned decimal or 0x-prefixed seed (implies -d)");
	puts("  RANDOMZ_CHART_TYPE  utf8, kitty, or sixel; command-line flags override it");
	puts("");
	puts("Deterministic mode never persists state. A seed starts at stream position");
	puts("zero; --state/--resume continues at its exact BLAKE3 byte position.");
	puts("Deterministic success metadata and all diagnostics are JSON on stderr;");
	puts("--state-stdout moves success state to the final stdout line.");
	puts("Without a seed, deterministic mode obtains 32 bytes from OS entropy.");
	puts("Seeded output, including alternate distributions, is byte-identical");
	puts("across supported operating systems and CPU architectures.");
	puts("");
	puts("Examples:");
	printf("  %s                    # Uniform random 0-99\n", program_name);
	printf("  %s d20                # Roll a 20-sided die\n", program_name);
	printf("  %s -n --mean 50 --stddev 10  # Normal, custom params\n", program_name);
	printf("  %s -d --seed 42       # Deterministic\n", program_name);
	printf("  state=$(%s -d --seed 42 d20 2>&1 >/dev/null)\n", program_name);
	printf("  %s --resume \"$state\" # Continue that exact sequence\n", program_name);
	printf("  packet=$(%s --seed 42 --state-stdout d20); "
		"state=$(printf '%%s\\n' \"$packet\" | tail -n 1)\n", program_name);
	printf("  %s --hex -c 5         # 5 hex numbers\n", program_name);
	printf("  echo -e 'a\\nb\\nc' | %s --choose\n", program_name);
	printf("  echo 'rare:1,common:10' | %s --weighted --delimiter ','\n", program_name);
	print_distribution_help(dist, renderer);
}

static distribution help_distribution_from_args(int argc, char **argv)
{
	distribution selected = normal_invocation(program_name) ? DIST_NORMAL : DIST_UNIFORM;
	for (int i = 1; i < argc; ++i) {
		distribution candidate = DIST_UNIFORM;
		if (strcmp(argv[i], "--normalized") == 0 || strcmp(argv[i], "-n") == 0) {
			candidate = DIST_NORMAL;
		} else if (strcmp(argv[i], "--exponential") == 0) {
			candidate = DIST_EXPONENTIAL;
		} else if (strcmp(argv[i], "--poisson") == 0) {
			candidate = DIST_POISSON;
		} else if (strcmp(argv[i], "--geometric") == 0) {
			candidate = DIST_GEOMETRIC;
		} else if (strcmp(argv[i], "--log-normal") == 0) {
			candidate = DIST_LOG_NORMAL;
		} else if (strcmp(argv[i], "--beta") == 0 ||
			strncmp(argv[i], "--beta=", 7) == 0) {
			candidate = DIST_BETA;
		} else if (strcmp(argv[i], "--gamma") == 0 ||
			strncmp(argv[i], "--gamma=", 8) == 0) {
			candidate = DIST_GAMMA;
		} else if (strcmp(argv[i], "--weibull") == 0 ||
			strncmp(argv[i], "--weibull=", 10) == 0) {
			candidate = DIST_WEIBULL;
		} else if (strcmp(argv[i], "--pareto") == 0 || strncmp(argv[i], "--pareto=", 9) == 0) {
			candidate = DIST_PARETO;
		} else if (strcmp(argv[i], "--zipf") == 0 || strncmp(argv[i], "--zipf=", 7) == 0) {
			candidate = DIST_ZIPF;
		} else if (strcmp(argv[i], "--binomial") == 0 || strncmp(argv[i], "--binomial=", 11) == 0) {
			candidate = DIST_BINOMIAL;
		} else if (strcmp(argv[i], "--cauchy") == 0) {
			candidate = DIST_CAUCHY;
		} else if (strcmp(argv[i], "--student-t") == 0 || strncmp(argv[i], "--student-t=", 12) == 0) {
			candidate = DIST_STUDENT_T;
		} else if (strcmp(argv[i], "--edge-biased") == 0) {
			candidate = DIST_EDGE_BIASED;
		} else if (strcmp(argv[i], "--log-uniform") == 0) {
			candidate = DIST_LOG_UNIFORM;
		}
		if (candidate == DIST_UNIFORM) continue;
		if (selected != DIST_UNIFORM && selected != candidate) return DIST_UNIFORM;
		selected = candidate;
	}
	return selected;
}

static bool test_file_exists(const char *path)
{
	FILE *file = fopen(path, "rb");
	if (file == NULL) return false;
	fclose(file);
	return true;
}

static char *find_test_executable(void)
{
#if defined(_WIN32)
	/* The CRT's argv[0] need not include a path. Use the loaded image. */
	const DWORD capacity = 32768;
	char *candidate = malloc(capacity);
	if (candidate == NULL) return NULL;
	DWORD length = GetModuleFileNameA(NULL, candidate, capacity);
	if (length > 0 && length < capacity) return candidate;
	free(candidate);
#else
	if (strchr(program_path, '/') != NULL) return NULL;
	const char *begin = getenv("PATH");
	if (begin == NULL || *program_path == '\0') return NULL;
	size_t name_len = strlen(program_path);
	for (;;) {
		const char *end = strchr(begin, ':');
		size_t dir_len = end == NULL ? strlen(begin) : (size_t)(end - begin);
		size_t prefix_len = dir_len == 0 ? 1 : dir_len;
		char *candidate = malloc(prefix_len + name_len + 2);
		if (candidate == NULL) return NULL;
		memcpy(candidate, dir_len == 0 ? "." : begin, prefix_len);
		candidate[prefix_len] = '/';
		memcpy(candidate + prefix_len + 1, program_path, name_len + 1);
		struct stat info;
		if (stat(candidate, &info) == 0 && S_ISREG(info.st_mode) &&
			access(candidate, X_OK) == 0) return candidate;
		free(candidate);
		if (end == NULL) break;
		begin = end + 1;
	}
#endif
	return NULL;
}

static char *relative_test_path(const char *executable, const char *suffix)
{
	const char *slash = strrchr(executable, '/');
	const char *backslash = strrchr(executable, '\\');
	const char *last = slash;
	if (backslash != NULL && (last == NULL || backslash > last)) last = backslash;
	if (last == NULL) return NULL;
	size_t directory_length = (size_t)(last - executable);
	size_t needed = directory_length + strlen(suffix) + 1;
	char *candidate = malloc(needed);
	if (candidate == NULL) return NULL;
	memcpy(candidate, executable, directory_length);
	memcpy(candidate + directory_length, suffix, strlen(suffix) + 1);
	return candidate;
}

static int run_test_suite(void)
{
	const char *depth = getenv("RANDOM_TEST_DEPTH");
	if (depth != NULL && strcmp(depth, "1") == 0) return 0;
	char *owned_executable = find_test_executable();
	const char *executable = owned_executable == NULL ? program_path : owned_executable;
	const char *path = getenv("RANDOM_TEST_FILE");
	char *owned_path = NULL;
	if (path == NULL || *path == '\0') {
		const char *suffixes[] = {
			"/tests/random_test", "/../tests/random_test", "/../../tests/random_test",
		};
		for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); ++i) {
			owned_path = relative_test_path(executable, suffixes[i]);
			if (owned_path != NULL && test_file_exists(owned_path)) {
				path = owned_path;
				break;
			}
			free(owned_path);
			owned_path = NULL;
		}
		if (path == NULL || *path == '\0') path = "tests/random_test";
	}
	if (!test_file_exists(path)) {
		print_errorf("test file not found: %s", path);
		free(owned_path);
		free(owned_executable);
		return 1;
	}
#if defined(_WIN32)
	/* _spawnlp joins argv into a Windows command line. A filename cannot
	 * contain double quotes, and the test-script path ends in a filename. */
	size_t capacity = strlen(path) + 3;
	char *quoted = malloc(capacity);
	if (quoted == NULL) {
		free(owned_path);
		free(owned_executable);
		print_error("out of memory preparing test path");
		return 1;
	}
	(void)snprintf(quoted, capacity, "\"%s\"", path);
	_putenv_s("FAST", "1");
	_putenv_s("RANDOM_TEST_DEPTH", "0");
	_putenv_s("RANDOM_TEST_CLI", executable);
	_putenv_s("RANDOM_TEST_CLI_KIND", RANDOM_CLI_KIND);
	intptr_t status = _spawnlp(_P_WAIT, "bash", "bash", "--", quoted, NULL);
	free(quoted);
	free(owned_path);
	free(owned_executable);
	if (status == -1) print_error("could not run test suite (bash is required on Windows)");
	return status == 0 ? 0 : 1;
#else
	pid_t child = fork();
	if (child == 0) {
		(void)setenv("FAST", "1", 1);
		(void)setenv("RANDOM_TEST_DEPTH", "0", 1);
		(void)setenv("RANDOM_TEST_CLI", executable, 1);
		(void)setenv("RANDOM_TEST_CLI_KIND", RANDOM_CLI_KIND, 1);
		execl(path, path, (char *)NULL);
		_exit(127);
	}
	if (child < 0) {
		print_error("could not start test suite");
		free(owned_path);
		free(owned_executable);
		return 1;
	}
	int status = 0;
	while (waitpid(child, &status, 0) < 0) {
		if (errno == EINTR) continue;
		print_error("could not wait for test suite");
		free(owned_path);
		free(owned_executable);
		return 1;
	}
	free(owned_path);
	free(owned_executable);
	return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : 1;
#endif
}

static int hex_value(char c)
{
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}

static bool parse_seed(const char *text, uint8_t out[32])
{
	size_t length = strlen(text);
	if (length == 0) return false;
	memset(out, 0, 32);

	if (length >= 2 && text[0] == '0' && (text[1] == 'x' || text[1] == 'X')) {
		const char *digits = text + 2;
		size_t count = length - 2;
		if (count == 0 || count > 64) return false;
		for (size_t i = 0; i < count; ++i) if (hex_value(digits[i]) < 0) return false;
		size_t byte_index = 32 - (count + 1) / 2;
		size_t digit_index = 0;
		if ((count & 1) != 0) {
			out[byte_index++] = (uint8_t)hex_value(digits[digit_index++]);
		}
		while (digit_index < count) {
			out[byte_index++] = (uint8_t)((hex_value(digits[digit_index]) << 4) |
				hex_value(digits[digit_index + 1]));
			digit_index += 2;
		}
		return true;
	}

	for (size_t i = 0; i < length; ++i) if (text[i] < '0' || text[i] > '9') return false;
	for (size_t i = 0; i < length; ++i) {
		unsigned carry = (unsigned)(text[i] - '0');
		for (size_t j = 32; j-- > 0;) {
			unsigned value = (unsigned)out[j] * 10U + carry;
			out[j] = (uint8_t)(value & 0xffU);
			carry = value >> 8;
		}
		if (carry != 0) return false;
	}
	return true;
}

static void select_distribution(options *opts, distribution value)
{
	opts->dist_cli = true;
	if (opts->dist_count > 0 && opts->dist == value) return;
	opts->dist = value;
	opts->dist_count++;
}

static bool json_key_allowed(const char *key, const char *const *allowed, size_t count)
{
	for (size_t i = 0; i < count; ++i) if (strcmp(key, allowed[i]) == 0) return true;
	return false;
}

static const char *json_string(const state_json_value *object, const char *key,
	bool required, char *error, size_t capacity)
{
	const state_json_value *value = state_json_get(object, key);
	if (value == NULL && !required) return NULL;
	if (value == NULL || value->kind != STATE_JSON_STRING) {
		snprintf(error, capacity, "state %s must be a string", key);
		return &json_type_error_marker;
	}
	return value->text;
}

static int inherit_fixed_state(const state_json_value *args, const char *key,
	bool *set, randomz_fixed *value, const char **text, char *error, size_t capacity)
{
	const char *source = json_string(args, key, false, error, capacity);
	if (source == &json_type_error_marker) return 1;
	if (source != NULL && !*set) {
		if (parse_fixed_arg(source, value) != RANDOMZ_OK) {
			snprintf(error, capacity, "state %s is invalid", key);
			return 1;
		}
		*set = true;
		*text = source;
	}
	return 0;
}

static int apply_state(options *opts, const char *range_literal)
{
	char error[256] = {0};
	state_json_value *root = NULL;
	if (state_json_parse(opts->state_text, &root, error, sizeof(error)) != 0) {
		print_errorf("invalid state JSON: %s", error[0] == '\0' ? "malformed value" : error);
		return 1;
	}
	opts->state_root = root;
	if (root->kind != STATE_JSON_OBJECT) { print_error("state JSON must be an object"); return 1; }
	static const char *const top_allowed[] = {
		"sv", "rv", "seed", "next_pos", "args", "notices", "warnings"
	};
	for (size_t i = 0; i < root->member_count; ++i) {
		if (!json_key_allowed(root->members[i].key, top_allowed,
			sizeof(top_allowed) / sizeof(top_allowed[0]))) {
			print_errorf("unknown state key: %s", root->members[i].key);
			return 1;
		}
	}
	const state_json_value *sv = state_json_get(root, "sv");
	if (sv == NULL || sv->kind != STATE_JSON_NUMBER || strcmp(sv->text, "3") != 0) {
		print_error("unsupported state schema version"); return 1;
	}
	const char *rv = json_string(root, "rv", true, error, sizeof(error));
	if (rv == &json_type_error_marker) { print_error(error); return 1; }
	(void)rv;
	const char *seed = json_string(root, "seed", true, error, sizeof(error));
	if (seed == &json_type_error_marker || strlen(seed) != 66 || seed[0] != '0' || seed[1] != 'x' ||
		!parse_seed(seed, opts->seed)) {
		print_error("state seed must be exactly 32 bytes of 0x-prefixed hexadecimal");
		return 1;
	}
	const char *position = json_string(root, "next_pos", true, error, sizeof(error));
	int64_t parsed_position;
	if (position == &json_type_error_marker || parse_safe_int(position, &parsed_position) != RANDOMZ_OK ||
		parsed_position < 0) {
		print_error("state next_pos must be a decimal string no larger than 2^53");
		return 1;
	}
	const state_json_value *args = state_json_get(root, "args");
	if (args == NULL || args->kind != STATE_JSON_OBJECT) {
		print_error("state args must be an object"); return 1;
	}
	for (size_t index = 0; index < 2; ++index) {
		const char *key = index == 0 ? "notices" : "warnings";
		const state_json_value *array = state_json_get(root, key);
		if (array != NULL) {
			if (array->kind != STATE_JSON_ARRAY) {
				print_errorf("state %s must be an array", key); return 1;
			}
			for (size_t item = 0; item < array->item_count; ++item) {
				if (array->items[item]->kind != STATE_JSON_STRING) {
					print_errorf("state %s must contain strings", key); return 1;
				}
			}
		}
	}
	static const char *const args_allowed[] = {"op", "distribution", "range", "count",
		"mean", "stddev", "rate", "scale", "lambda", "alpha", "beta", "shape", "precision", "binary",
		"encoding", "delim", "p", "ranks", "trials", "df", "location"};
	for (size_t i = 0; i < args->member_count; ++i) {
		if (!json_key_allowed(args->members[i].key, args_allowed,
			sizeof(args_allowed) / sizeof(args_allowed[0]))) {
			print_errorf("unknown state args key: %s", args->members[i].key);
			return 1;
		}
	}
	bool stdin_mode = opts->choose || opts->shuffle || opts->weighted;
	if (!stdin_mode && !opts->dist_cli && range_literal == NULL) {
		const char *operation = json_string(args, "op", false, error, sizeof(error));
		if (operation == &json_type_error_marker) { print_error(error); return 1; }
		if (operation != NULL) {
			if (strcmp(operation, "choose") == 0) opts->choose = true;
			else if (strcmp(operation, "shuffle") == 0) opts->shuffle = true;
			else if (strcmp(operation, "weighted") == 0) opts->weighted = true;
			else { print_error("state operation is unsupported"); return 1; }
		}
		const char *dist = json_string(args, "distribution", false, error, sizeof(error));
		if (dist == &json_type_error_marker) { print_error(error); return 1; }
		if (dist != NULL) {
			if (strcmp(dist, "uniform") == 0) opts->dist = DIST_UNIFORM;
			else if (strcmp(dist, "normal") == 0) opts->dist = DIST_NORMAL;
			else if (strcmp(dist, "exponential") == 0) opts->dist = DIST_EXPONENTIAL;
			else if (strcmp(dist, "poisson") == 0) opts->dist = DIST_POISSON;
			else if (strcmp(dist, "geometric") == 0) opts->dist = DIST_GEOMETRIC;
			else if (strcmp(dist, "log-normal") == 0) opts->dist = DIST_LOG_NORMAL;
			else if (strcmp(dist, "beta") == 0) opts->dist = DIST_BETA;
			else if (strcmp(dist, "gamma") == 0) opts->dist = DIST_GAMMA;
			else if (strcmp(dist, "weibull") == 0) opts->dist = DIST_WEIBULL;
			else if (strcmp(dist, "pareto") == 0) opts->dist = DIST_PARETO;
			else if (strcmp(dist, "zipf") == 0) opts->dist = DIST_ZIPF;
			else if (strcmp(dist, "binomial") == 0) opts->dist = DIST_BINOMIAL;
			else if (strcmp(dist, "cauchy") == 0) opts->dist = DIST_CAUCHY;
			else if (strcmp(dist, "student-t") == 0) opts->dist = DIST_STUDENT_T;
			else if (strcmp(dist, "edge-biased") == 0) opts->dist = DIST_EDGE_BIASED;
			else if (strcmp(dist, "log-uniform") == 0) opts->dist = DIST_LOG_UNIFORM;
			else { print_error("state distribution is unsupported"); return 1; }
			opts->dist_count = opts->dist == DIST_UNIFORM ? 0 : 1;
		}
	}
	const char *text;
	if (!opts->count_set && !opts->stream) {
		text = json_string(args, "count", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			if (parse_safe_int(text, &opts->count) != RANDOMZ_OK || opts->count < 0) {
				print_error("state count is invalid"); return 1;
			}
			opts->count_set = true;
		}
	}
	if (range_literal == NULL && !opts->start_set) {
		text = json_string(args, "range", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			bool exclusive;
			const char *separator = strstr(text, "..");
			if (separator == NULL || strstr(separator + 2, "..") != NULL ||
				separator == text || separator[2] == '\0' || text[0] == 'd' ||
				parse_range_literal(text, &opts->start, &opts->end, &exclusive) != RANDOMZ_OK || exclusive) {
				print_error("state range must be canonical M..N"); return 1;
			}
			opts->start_set = opts->end_set = true;
		}
	}
	if (!opts->delimiter_set) {
		text = json_string(args, "delim", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			opts->delimiter = text;
		}
	}
	if (!opts->encoding_set) {
		text = json_string(args, "encoding", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			opts->binary_output = opts->hex_output = opts->base64_output = false;
			if (strcmp(text, "text") == 0) {}
			else if (strcmp(text, "hex") == 0) opts->hex_output = true;
			else if (strcmp(text, "raw") == 0) opts->binary_output = true;
			else if (strcmp(text, "binary-hex") == 0) opts->binary_output = opts->hex_output = true;
			else if (strcmp(text, "base64") == 0) opts->binary_output = opts->base64_output = true;
			else { print_error("state encoding is unsupported"); return 1; }
		}
	}
	const state_json_value *binary = state_json_get(args, "binary");
	if (binary != NULL && binary->kind != STATE_JSON_BOOL) {
		print_error("state binary must be boolean"); return 1;
	}
	int fixed_error = 0;
	if ((opts->dist == DIST_GEOMETRIC || opts->dist == DIST_BINOMIAL) && !opts->probability_set) {
		text = json_string(args, "p", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			if (parse_probability_arg(text, &opts->probability) != RANDOMZ_OK ||
				(opts->dist == DIST_GEOMETRIC && opts->probability.m == 0)) {
				print_error("state p is invalid"); return 1;
			}
			opts->probability_set = true;
			opts->probability_text = text;
		}
	}
	if (!(opts->choose || opts->shuffle || opts->weighted)) switch (opts->dist) {
	case DIST_NORMAL:
	case DIST_LOG_NORMAL:
		fixed_error = inherit_fixed_state(args, "mean", &opts->mean_set, &opts->mean,
			&opts->mean_text, error, sizeof(error)) ||
			inherit_fixed_state(args, "stddev", &opts->stddev_set, &opts->stddev,
				&opts->stddev_text, error, sizeof(error));
		break;
	case DIST_EXPONENTIAL:
		fixed_error = inherit_fixed_state(args, "rate", &opts->rate_set, &opts->rate,
			&opts->rate_text, error, sizeof(error));
		break;
	case DIST_GAMMA:
	case DIST_WEIBULL:
	case DIST_PARETO:
		fixed_error = inherit_fixed_state(args, "shape", &opts->shape_set, &opts->shape,
			&opts->shape_text, error, sizeof(error)) ||
			(opts->dist == DIST_GAMMA
				? inherit_fixed_state(args, "rate", &opts->rate_set, &opts->rate,
					&opts->rate_text, error, sizeof(error))
				: inherit_fixed_state(args, "scale", &opts->scale_set, &opts->scale,
					&opts->scale_text, error, sizeof(error)));
		break;
	case DIST_ZIPF:
		fixed_error = inherit_fixed_state(args, "shape", &opts->shape_set, &opts->shape,
			&opts->shape_text, error, sizeof(error));
		if (!opts->ranks_set) {
			int64_t ranks;
			text = json_string(args, "ranks", false, error, sizeof(error));
			if (text == &json_type_error_marker) { print_error(error); return 1; }
			if (text != NULL) {
				if (parse_safe_int(text, &ranks) != RANDOMZ_OK || ranks < 1 || ranks > 1048576) {
					print_error("state ranks are invalid"); return 1;
				}
				opts->ranks_set = true;
				opts->ranks = (uint32_t)ranks;
			}
		}
		break;
	case DIST_BINOMIAL:
		if (!opts->trials_set) {
			int64_t trials;
			text = json_string(args, "trials", false, error, sizeof(error));
			if (text == &json_type_error_marker) { print_error(error); return 1; }
			if (text != NULL) {
				if (parse_safe_int(text, &trials) != RANDOMZ_OK || trials < 0 || trials > 2097152) {
					print_error("state trials are invalid"); return 1;
				}
				opts->trials_set = true;
				opts->trials = (uint32_t)trials;
			}
		}
		break;
	case DIST_CAUCHY:
	case DIST_STUDENT_T:
		fixed_error = (opts->dist == DIST_CAUCHY
			? inherit_fixed_state(args, "location", &opts->location_set, &opts->location,
				&opts->location_text, error, sizeof(error))
			: inherit_fixed_state(args, "df", &opts->shape_set, &opts->shape,
				&opts->shape_text, error, sizeof(error))) ||
			inherit_fixed_state(args, "scale", &opts->scale_set, &opts->scale,
				&opts->scale_text, error, sizeof(error));
		break;
	case DIST_POISSON:
		fixed_error = inherit_fixed_state(args, "mean", &opts->mean_set, &opts->mean,
			&opts->mean_text, error, sizeof(error)) ||
			inherit_fixed_state(args, "lambda", &opts->lambda_set, &opts->lambda,
				&opts->lambda_text, error, sizeof(error));
		break;
	case DIST_BETA:
		fixed_error = inherit_fixed_state(args, "alpha", &opts->alpha_set, &opts->alpha,
			&opts->alpha_text, error, sizeof(error)) ||
			inherit_fixed_state(args, "beta", &opts->beta_set, &opts->beta,
				&opts->beta_text, error, sizeof(error));
		break;
	case DIST_EDGE_BIASED:
	case DIST_LOG_UNIFORM:
	case DIST_UNIFORM:
	case DIST_GEOMETRIC:
		break;
	}
	if (fixed_error) {
		print_error(error); return 1;
	}
	if ((opts->stddev_set && opts->stddev.m <= 0) ||
		(opts->rate_set && opts->rate.m <= 0) ||
		(opts->scale_set && opts->scale.m <= 0) ||
		(opts->lambda_set && opts->lambda.m <= 0) ||
		(opts->alpha_set && opts->alpha.m <= 0) ||
		(opts->beta_set && opts->beta.m <= 0) || (opts->shape_set && opts->shape.m <= 0)) {
		print_error("state distribution scale/shape parameters must be positive");
		return 1;
	}
	if (!opts->precision_set) {
		text = json_string(args, "precision", false, error, sizeof(error));
		if (text == &json_type_error_marker) { print_error(error); return 1; }
		if (text != NULL) {
			int64_t precision;
			if (parse_safe_int(text, &precision) != RANDOMZ_OK || precision < 0 ||
				precision > MAX_FRACTION_DIGITS) {
				print_error("state precision is invalid"); return 1;
			}
			opts->precision = (size_t)precision;
			opts->precision_set = true;
		}
	}
	opts->seed_set = true;
	opts->state_position = (uint64_t)parsed_position;
	opts->deterministic = true;
	return 0;
}

static char *read_state_text(void)
{
	const size_t maximum = 1048576;
	char *text = malloc(maximum + 2);
	if (text == NULL) return NULL;
	size_t length = fread(text, 1, maximum + 1, stdin);
	if (ferror(stdin) || length > maximum || memchr(text, 0, length) != NULL) {
		free(text); return NULL;
	}
	text[length] = '\0';
	bool nonspace = false;
	for (size_t i = 0; i < length; ++i) if (!isspace((unsigned char)text[i])) nonspace = true;
	if (!nonspace) { free(text); return NULL; }
	return text;
}

static int require_next(int argc, char **argv, int *index, const char *message,
	const char **value)
{
	(*index)++;
	if (*index >= argc) {
		print_error(message);
		return 1;
	}
	*value = argv[*index];
	return 0;
}

static const char *attached_option_value(const char *argument, const char *name)
{
	size_t length = strlen(name);
	return strncmp(argument, name, length) == 0 && argument[length] == '='
		? argument + length + 1 : NULL;
}

static int parse_arguments(int argc, char **argv, options *opts)
{
	memset(opts, 0, sizeof(*opts));
	opts->dist = DIST_UNIFORM;
	opts->delimiter = "\n";
	opts->precision = DEFAULT_FRACTION_DIGITS;
	opts->deterministic = deterministic_invocation(program_name);
	if (normal_invocation(program_name)) select_distribution(opts, DIST_NORMAL);

	const char *range_literal = NULL;
	int positional_count = 0;
	for (int i = 1; i < argc; ++i) {
		const char *arg = argv[i];
		const char *value;
		if (strcmp(arg, "--about") == 0 || strcmp(arg, "-a") == 0) {
			print_about();
			if (fflush(stdout) == EOF || ferror(stdout)) {
				print_error("stdout write failed");
				exit(1);
			}
			exit(0);
		} else if (strcmp(arg, "--help") == 0 || strcmp(arg, "-h") == 0) {
			distribution help_dist = help_distribution_from_args(argc, argv);
			chart_renderer renderer = CHART_UTF8;
			if (help_dist != DIST_UNIFORM &&
				!chart_renderer_for_help(argc, argv, &renderer)) return 1;
			print_help(help_dist, renderer);
			if (fflush(stdout) == EOF || ferror(stdout)) {
				print_error("stdout write failed");
				exit(1);
			}
			exit(0);
		} else if (strcmp(arg, "--test") == 0) {
			exit(run_test_suite());
		} else if (strcmp(arg, "--stream") == 0) {
			opts->stream = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--deterministic") == 0 || strcmp(arg, "-d") == 0) {
			opts->deterministic = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--true-random") == 0) {
			opts->force_true_random = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--normalized") == 0 || strcmp(arg, "-n") == 0) {
			select_distribution(opts, DIST_NORMAL);
		} else if (strcmp(arg, "--exponential") == 0) {
			select_distribution(opts, DIST_EXPONENTIAL);
		} else if (strcmp(arg, "--poisson") == 0) {
			select_distribution(opts, DIST_POISSON);
		} else if (strcmp(arg, "--geometric") == 0) {
			select_distribution(opts, DIST_GEOMETRIC);
		} else if (strcmp(arg, "--log-normal") == 0) {
			select_distribution(opts, DIST_LOG_NORMAL);
#if RANDOM_CLI_DICE
		} else if (strcmp(arg, "--dice") == 0 || attached_option_value(arg, "--dice") ||
			strcmp(arg, "--dice-only") == 0 || attached_option_value(arg, "--dice-only")) {
			if (opts->dice_rolls) { print_error("specify one dice mode"); return 1; }
			opts->dice_only = strncmp(arg, "--dice-only", 11) == 0;
			value = attached_option_value(arg, opts->dice_only ? "--dice-only" : "--dice");
			if (!value && i + 1 < argc) value = argv[++i];
			if (!dice_shape(value, &opts->dice_rolls, &opts->dice_sides)) {
				print_error("dice shape must be MdN (1..4096 rolls, 2..4294967295 sides)"); return 1;
			}
			opts->deterministic = opts->generation_option_seen = true;
		} else if (strcmp(arg, "--dice-unordered") == 0) {
			opts->dice_unordered = opts->generation_option_seen = true;
		} else if (strcmp(arg, "--dice-source") == 0 || attached_option_value(arg, "--dice-source")) {
			value = attached_option_value(arg, "--dice-source");
			if (!value && i + 1 < argc) value = argv[++i];
			if (!value || !*value || strcmp(value, "-") == 0 || opts->dice_source) {
				print_error("--dice-source requires one explicit file path"); return 1;
			}
			opts->dice_source = value;
			opts->generation_option_seen = true;
#endif
		} else if (strcmp(arg, "--edge-biased") == 0 || strcmp(arg, "--log-uniform") == 0) {
			select_distribution(opts, strcmp(arg, "--edge-biased") == 0 ? DIST_EDGE_BIASED : DIST_LOG_UNIFORM);
		} else if (strcmp(arg, "--cauchy") == 0) {
			select_distribution(opts, DIST_CAUCHY);
		} else if (strcmp(arg, "--beta") == 0 || attached_option_value(arg, "--beta") != NULL ||
			strcmp(arg, "--gamma") == 0 || attached_option_value(arg, "--gamma") != NULL ||
			strcmp(arg, "--weibull") == 0 || attached_option_value(arg, "--weibull") != NULL ||
			strcmp(arg, "--pareto") == 0 || attached_option_value(arg, "--pareto") != NULL ||
			strcmp(arg, "--zipf") == 0 || attached_option_value(arg, "--zipf") != NULL ||
			strcmp(arg, "--binomial") == 0 || attached_option_value(arg, "--binomial") != NULL ||
			strcmp(arg, "--student-t") == 0 || attached_option_value(arg, "--student-t") != NULL) {
			bool is_beta = strncmp(arg, "--beta", 6) == 0;
			bool is_gamma = strncmp(arg, "--gamma", 7) == 0;
			bool is_weibull = strncmp(arg, "--weibull", 9) == 0;
			bool is_pareto = strncmp(arg, "--pareto", 8) == 0;
			bool is_binomial = strncmp(arg, "--binomial", 10) == 0;
			bool is_student_t = strncmp(arg, "--student-t", 11) == 0;
			const char *flag = is_beta ? "--beta" : is_gamma ? "--gamma" :
				is_weibull ? "--weibull" : is_pareto ? "--pareto" : is_binomial ? "--binomial" :
				is_student_t ? "--student-t" : "--zipf";
			select_distribution(opts, is_beta ? DIST_BETA : is_gamma ? DIST_GAMMA :
				is_weibull ? DIST_WEIBULL : is_pareto ? DIST_PARETO : is_binomial ? DIST_BINOMIAL :
				is_student_t ? DIST_STUDENT_T : DIST_ZIPF);
			value = attached_option_value(arg, flag);
			if (value != NULL && *value == '\0') {
				print_errorf("%s value must be a number", flag);
				return 1;
			}
			if (value == NULL && i + 1 < argc) {
				randomz_fixed candidate_fixed;
				int64_t range_start, range_end;
				bool range_exclusive;
				const char *candidate = argv[i + 1];
				bool numeric = parse_fixed_arg(candidate, &candidate_fixed) == RANDOMZ_OK;
				bool range = parse_range_literal(candidate, &range_start, &range_end,
					&range_exclusive) == RANDOMZ_OK;
				if (numeric || (candidate[0] != '-' && !range)) value = argv[++i];
			}
			if (value != NULL && is_binomial) {
				int64_t trials;
				if (parse_safe_int(value, &trials) != RANDOMZ_OK || trials < 0 || trials > 2097152) {
					print_error("Binomial trials must be a whole number in [0, 2097152]");
					return 1;
				}
				opts->trials_set = true;
				opts->trials = (uint32_t)trials;
			} else if (value != NULL) {
				randomz_fixed *parameter = is_beta ? &opts->beta : &opts->shape;
				if (parse_fixed_arg(value, parameter) != RANDOMZ_OK) {
					print_errorf("%s value must be a number", flag);
					return 1;
				}
				if (parameter->m <= 0) {
					print_errorf("%s parameter must be positive", flag);
					return 1;
				}
				if (!is_beta) {
					opts->shape_set = true;
					opts->shape_text = value;
				} else {
					opts->beta_set = true;
					opts->beta_text = value;
				}
			}
		} else if (strcmp(arg, "--binaryoutput") == 0 || strcmp(arg, "-b") == 0) {
			opts->binary_output = true;
			opts->encoding_set = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--hex") == 0) {
			opts->hex_output = true;
			opts->encoding_set = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--base64") == 0) {
			opts->base64_output = true;
			opts->encoding_set = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--state-stdout") == 0) {
			opts->state_stdout = true;
			opts->deterministic = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--choose") == 0) {
			opts->choose = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--shuffle") == 0) {
			opts->shuffle = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--weighted") == 0) {
			opts->weighted = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--no-wait") == 0) {
			opts->no_wait = true;
			opts->generation_option_seen = true;
		} else if (strcmp(arg, "--view") == 0) {
			opts->view = true;
		} else if (strcmp(arg, "--kitty") == 0 || strcmp(arg, "--sixel") == 0 ||
			strcmp(arg, "--utf8") == 0 || strcmp(arg, "--utf8-graphics") == 0) {
			opts->chart_renderer_flag = true;
		} else if (strncmp(arg, "--random-source=", 16) == 0) {
			opts->generation_option_seen = true;
			opts->random_source = arg + 16;
			if (*opts->random_source == '\0') {
				print_error("--random-source requires a path");
				return 1;
			}
		} else if (strcmp(arg, "--random-source") == 0) {
			opts->generation_option_seen = true;
			if (require_next(argc, argv, &i, "--random-source requires a path", &value)) return 1;
			if (*value == '\0') {
				print_error("--random-source requires a path");
				return 1;
			}
			opts->random_source = value;
		} else if (strcmp(arg, "--delimiter") == 0 || strcmp(arg, "--delim") == 0) {
			opts->generation_option_seen = true;
			if (require_next(argc, argv, &i, "--delimiter requires a value", &value)) return 1;
			if (!state_json_valid_utf8(value)) {
				print_error("--delimiter must be valid UTF-8");
				return 1;
			}
			opts->delimiter = value;
			opts->delimiter_set = true;
		} else if (strcmp(arg, "--count") == 0 || strcmp(arg, "-c") == 0) {
			opts->generation_option_seen = true;
			if (require_next(argc, argv, &i, "--count requires a number", &value)) return 1;
			if (parse_safe_int(value, &opts->count) != RANDOMZ_OK || opts->count < 0) {
				print_error("--count must be a nonnegative whole number no larger than 2^53");
				return 1;
			}
			opts->count_set = true;
		} else if (strcmp(arg, "--precision") == 0 || strcmp(arg, "--truncate") == 0 ||
			attached_option_value(arg, "--precision") != NULL ||
			attached_option_value(arg, "--truncate") != NULL) {
			opts->generation_option_seen = true;
			const char *name = strncmp(arg, "--truncate", 10) == 0
				? "--truncate" : "--precision";
			value = attached_option_value(arg, name);
			if (value == NULL) {
				if (++i >= argc) {
					print_errorf("%s requires a number", name);
					return 1;
				}
				value = argv[i];
			}
			if (*value == '\0') {
				print_errorf("%s requires a number", name);
				return 1;
			}
			int64_t precision;
			if (parse_safe_int(value, &precision) != RANDOMZ_OK ||
				precision < 0 || precision > MAX_FRACTION_DIGITS) {
				print_errorf("%s must be a whole number from 0 to 18", name);
				return 1;
			}
			opts->precision = (size_t)precision;
			opts->precision_set = true;
		} else if (strcmp(arg, "--seed") == 0) {
			opts->generation_option_seen = true;
			if (require_next(argc, argv, &i, "--seed requires a value", &value)) return 1;
			if (!parse_seed(value, opts->seed)) {
				print_errorf("--seed must be an unsigned decimal or 0x-prefixed "
					"hexadecimal integer smaller than 2^256, got: %s", value);
				return 1;
			}
			opts->seed_set = true;
			opts->deterministic = true;
		} else if (strcmp(arg, "--state") == 0 || strcmp(arg, "--resume") == 0) {
			opts->generation_option_seen = true;
			if (opts->state_set) {
				print_error("only one --state/--resume may be specified"); return 1;
			}
			opts->state_set = true;
			if (i + 1 < argc && strcmp(argv[i + 1], "-") == 0) {
				opts->state_from_stdin = true;
				i++;
			} else if (i + 1 < argc) {
				const char *candidate = argv[i + 1];
				while (isspace((unsigned char)*candidate)) candidate++;
				if (*candidate == '{') opts->state_text = argv[++i];
				else opts->state_from_stdin = true;
			} else opts->state_from_stdin = true;
			opts->deterministic = true;
		} else if (attached_option_value(arg, "--state") != NULL ||
			attached_option_value(arg, "--resume") != NULL) {
			opts->generation_option_seen = true;
			if (opts->state_set) {
				print_error("only one --state/--resume may be specified"); return 1;
			}
			opts->state_set = true;
			value = attached_option_value(arg, "--state");
			if (value == NULL) value = attached_option_value(arg, "--resume");
			if (*value == '\0') {
				print_error("--state/--resume= requires inline JSON or '-'"); return 1;
			}
			if (strcmp(value, "-") == 0) opts->state_from_stdin = true;
			else opts->state_text = value;
			opts->deterministic = true;
		} else if (strcmp(arg, "--mean") == 0 ||
			attached_option_value(arg, "--mean") != NULL) {
			value = attached_option_value(arg, "--mean");
			if (value == NULL && require_next(argc, argv, &i,
				"--mean requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--mean requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->mean) != RANDOMZ_OK) {
				print_error("--mean value must be a number");
				return 1;
			}
			opts->mean_set = true;
			opts->mean_text = value;
		} else if (strcmp(arg, "--stddev") == 0 ||
			attached_option_value(arg, "--stddev") != NULL) {
			value = attached_option_value(arg, "--stddev");
			if (value == NULL && require_next(argc, argv, &i,
				"--stddev requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--stddev requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->stddev) != RANDOMZ_OK) {
				print_error("--stddev value must be a number");
				return 1;
			}
			if (opts->stddev.m <= 0) {
				print_error("--stddev must be positive");
				return 1;
			}
			opts->stddev_set = true;
			opts->stddev_text = value;
		} else if (strcmp(arg, "--rate") == 0 ||
			attached_option_value(arg, "--rate") != NULL) {
			value = attached_option_value(arg, "--rate");
			if (value == NULL && require_next(argc, argv, &i,
				"--rate requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--rate requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->rate) != RANDOMZ_OK) {
				print_error("--rate value must be a number");
				return 1;
			}
			if (opts->rate.m <= 0) {
				print_error("--rate must be positive");
				return 1;
			}
			opts->rate_set = true;
			opts->rate_text = value;
		} else if (strcmp(arg, "--scale") == 0 ||
			attached_option_value(arg, "--scale") != NULL) {
			value = attached_option_value(arg, "--scale");
			if (value == NULL && require_next(argc, argv, &i,
				"--scale requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--scale requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->scale) != RANDOMZ_OK) {
				print_error("--scale value must be a number");
				return 1;
			}
			if (opts->scale.m <= 0) {
				print_error("--scale must be positive");
				return 1;
			}
			opts->scale_set = true;
			opts->scale_text = value;
		} else if (strcmp(arg, "--lambda") == 0 ||
			attached_option_value(arg, "--lambda") != NULL) {
			value = attached_option_value(arg, "--lambda");
			if (value == NULL && require_next(argc, argv, &i,
				"--lambda requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--lambda requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->lambda) != RANDOMZ_OK) {
				print_error("--lambda value must be a number");
				return 1;
			}
			if (opts->lambda.m <= 0) {
				print_error("--lambda must be positive");
				return 1;
			}
			opts->lambda_set = true;
			opts->lambda_text = value;
		} else if (strcmp(arg, "--location") == 0 || attached_option_value(arg, "--location") != NULL) {
			const char *message = "--location requires a number";
			value = attached_option_value(arg, "--location");
			if (value == NULL && require_next(argc, argv, &i, message, &value)) return 1;
			if (parse_fixed_arg(value, &opts->location) != RANDOMZ_OK) {
				print_error(message); return 1;
			}
			opts->location_set = true;
			opts->location_text = value;
		} else if (strcmp(arg, "--ranks") == 0 || attached_option_value(arg, "--ranks") != NULL) {
			const char *message = "--ranks must be a whole number in [1, 1048576]";
			int64_t ranks;
			value = attached_option_value(arg, "--ranks");
			if (value == NULL && require_next(argc, argv, &i, message, &value)) return 1;
			if (parse_safe_int(value, &ranks) != RANDOMZ_OK || ranks < 1 || ranks > 1048576) {
				print_error(message); return 1;
			}
			opts->ranks_set = true;
			opts->ranks = (uint32_t)ranks;
		} else if (strcmp(arg, "--probability") == 0 || attached_option_value(arg, "--probability") != NULL) {
			value = attached_option_value(arg, "--probability");
			if (value == NULL && require_next(argc, argv, &i, "--probability requires a number", &value)) return 1;
			if (parse_probability_arg(value, &opts->probability) != RANDOMZ_OK) {
				print_error("--probability must be in (0,1] using decimal, scientific, or 2^N syntax"); return 1;
			}
			opts->probability_set = true;
			opts->probability_text = value;
		} else if (strcmp(arg, "--alpha") == 0 ||
			attached_option_value(arg, "--alpha") != NULL) {
			value = attached_option_value(arg, "--alpha");
			if (value == NULL && require_next(argc, argv, &i,
				"--alpha requires a number", &value)) return 1;
			if (*value == '\0') { print_error("--alpha requires a number"); return 1; }
			if (parse_fixed_arg(value, &opts->alpha) != RANDOMZ_OK) {
				print_error("--alpha value must be a number");
				return 1;
			}
			if (opts->alpha.m <= 0) {
				print_error("--alpha must be positive");
				return 1;
			}
			opts->alpha_set = true;
			opts->alpha_text = value;
		} else {
			if (strncmp(arg, "--", 2) == 0) {
				print_errorf("unknown option: %s", arg);
				return 1;
			}
			if (positional_count == 0) range_literal = arg;
			positional_count++;
		}
	}

#if RANDOM_CLI_DICE
	if (!opts->dice_rolls && (opts->dice_source || opts->dice_unordered)) {
		print_error("dice modifiers require --dice or --dice-only"); return 1;
	}
	if (opts->dice_rolls) {
		const char *configured_seed = getenv(RANDOM_CLI_SEED_ENV);
		if (opts->seed_set || opts->state_set || (configured_seed && *configured_seed)) {
			print_error("dice modes cannot be combined with a seed or continuation"); return 1;
		}
		if (opts->dice_only && (opts->random_source || opts->no_wait)) {
			print_error("--dice-only cannot use an OS entropy option"); return 1;
		}
	}
#endif
	if (opts->state_set && opts->seed_set) {
		print_error("--state/--resume and --seed are mutually exclusive"); return 1;
	}
	if (opts->state_set && opts->random_source != NULL) {
		print_error("--state/--resume cannot be combined with --random-source"); return 1;
	}
	if (opts->state_set && opts->no_wait) {
		print_error("--state/--resume cannot be combined with --no-wait"); return 1;
	}
	if (opts->state_from_stdin && (opts->choose || opts->shuffle || opts->weighted)) {
		print_error("--choose, --shuffle, and --weighted require inline --state JSON"); return 1;
	}
	if (opts->state_from_stdin) {
		opts->state_owned_text = read_state_text();
		if (opts->state_owned_text == NULL) {
			print_error("--state expected one JSON object on stdin no larger than 1048576 bytes");
			return 1;
		}
		opts->state_text = opts->state_owned_text;
	}
	if (opts->state_set) {
		if (apply_state(opts, range_literal) != 0) return 1;
		if (opts->state_from_stdin && (opts->choose || opts->shuffle || opts->weighted)) {
			print_error("--choose, --shuffle, and --weighted require inline --state JSON"); return 1;
		}
	}

	if (opts->view && positional_count > 0 && !fuzz_distribution(opts->dist)) {
		print_error("--view does not accept a range");
		return 1;
	}
	if (positional_count > 1) {
		print_error("expected at most one range (dN, M-N, M..N, or M...N)");
		return 1;
	}
	if (positional_count > 0 && !range_distribution(opts->dist)) {
		print_error("ranges do not apply to the selected distribution");
		return 1;
	}
	if (positional_count > 0 && opts->dist == DIST_NORMAL &&
		(opts->mean_set || opts->stddev_set)) {
		print_error("a range cannot be combined with custom normal parameters");
		return 1;
	}
	if (range_literal != NULL) {
		bool exclusive;
		if (parse_range_literal(range_literal, &opts->start, &opts->end,
			&exclusive) != RANDOMZ_OK) {
			print_error("range must be dN, M-N, M..N, or M...N using positive dN and whole-number bounds no larger than 2^53 in magnitude");
			return 1;
		}
		if (exclusive) {
			if (opts->start >= opts->end) {
				print_error("an end-exclusive range must have M < N");
				return 1;
			}
			opts->end--;
		}
		opts->start_set = true;
		opts->end_set = true;
	}

	if (opts->dist_count > 1) {
		print_error("only one distribution type can be specified");
		return 1;
	}
	if (opts->dist == DIST_LOG_UNIFORM && opts->start_set && opts->start < 1) {
		print_error("log-uniform sizes must be positive"); return 1;
	}
	if (opts->view && fuzz_distribution(opts->dist) && opts->start_set &&
		(opts->start > opts->end || opts->end - opts->start >= MAX_EXACT_INTEGER)) {
		print_error("fuzz chart range must be ordered and contain at most 2^53 values"); return 1;
	}
	if (opts->chart_renderer_flag && !opts->view) {
		print_error("--kitty, --sixel, --utf8, and --utf8-graphics require --help or --view");
		return 1;
	}
	if (opts->view && opts->dist_count != 1) {
		print_error("--view requires exactly one alternate distribution");
		return 1;
	}
	if (opts->view && opts->generation_option_seen) {
		print_error("--view cannot be combined with generation, stdin, range, or output options");
		return 1;
	}
	int stdin_modes = (opts->choose ? 1 : 0) + (opts->shuffle ? 1 : 0) +
		(opts->weighted ? 1 : 0);
	if (stdin_modes > 1) {
		print_error("only one stdin operation can be specified");
		return 1;
	}
	if (opts->base64_output && !opts->binary_output) {
		print_error("--base64 requires --binaryoutput");
		return 1;
	}
	if (opts->stream && stdin_modes > 0) {
		print_error("--stream requires number or binary generation");
		return 1;
	}
	opts->unbounded = (opts->stream || opts->binary_output) && !opts->count_set;
	if (opts->state_stdout && opts->unbounded) {
		print_error("streaming with --state-stdout requires --count");
		return 1;
	}
	if (opts->state_stdout && opts->binary_output &&
		!opts->hex_output && !opts->base64_output) {
		print_error("--state-stdout requires --hex or --base64 with binary output");
		return 1;
	}
	if (opts->state_stdout && opts->force_true_random) {
		print_error("--state-stdout cannot be combined with --true-random");
		return 1;
	}
	if (opts->hex_output && opts->base64_output) {
		print_error("--hex and --base64 are mutually exclusive");
		return 1;
	}
	if (opts->binary_output && opts->precision_set) {
		print_error("--precision/--truncate do not apply to binary output");
		return 1;
	}
	if (opts->mean_set && !(opts->dist == DIST_NORMAL || opts->dist == DIST_POISSON ||
		opts->dist == DIST_LOG_NORMAL)) {
		print_error("--mean is not used by the selected distribution");
		return 1;
	}
	if (opts->stddev_set && !(opts->dist == DIST_NORMAL || opts->dist == DIST_LOG_NORMAL)) {
		print_error("--stddev is not used by the selected distribution");
		return 1;
	}
	if (opts->rate_set && opts->dist != DIST_EXPONENTIAL && opts->dist != DIST_GAMMA) {
		print_error("--rate requires --exponential or --gamma");
		return 1;
	}
	if (opts->dist == DIST_GAMMA &&
		((opts->shape_set && (opts->shape.e < -20 || opts->shape.e > 20)) ||
		 (opts->rate_set && (opts->rate.e < -20 || opts->rate.e > 20)))) {
		print_error("Gamma shape and rate must be in [2^-20, 2^21)");
		return 1;
	}
	if (opts->scale_set && opts->dist != DIST_WEIBULL && opts->dist != DIST_PARETO &&
		opts->dist != DIST_CAUCHY && opts->dist != DIST_STUDENT_T) {
		print_error("--scale requires --weibull, --pareto, --cauchy, or --student-t");
		return 1;
	}
	if (opts->dist == DIST_WEIBULL &&
		((opts->shape_set && (opts->shape.e < -3 || opts->shape.e > 20)) ||
		 (opts->scale_set && (opts->scale.e < -20 || opts->scale.e > 20)))) {
		print_error("Weibull shape must be in [2^-3, 2^21) and scale in [2^-20, 2^21)");
		return 1;
	}
	if (opts->dist == DIST_PARETO &&
		((opts->shape_set && (opts->shape.e < 0 || opts->shape.e > 20)) ||
		 (opts->scale_set && (opts->scale.e < -20 || opts->scale.e > 20)))) {
		print_error("Pareto shape must be in [1, 2^21) and scale in [2^-20, 2^21)");
		return 1;
	}
	if (opts->ranks_set && opts->dist != DIST_ZIPF) {
		print_error("--ranks requires --zipf"); return 1;
	}
	if (opts->dist == DIST_ZIPF && opts->shape_set &&
		(opts->shape.e < -3 || opts->shape.e > 1 ||
		 (opts->shape.e == 1 && opts->shape.m != randomz_fixed_from_int(2).m))) {
		print_error("Zipf exponent must be in [1/8, 2]"); return 1;
	}
	if (opts->location_set && opts->dist != DIST_CAUCHY) {
		print_error("--location requires --cauchy"); return 1;
	}
	if ((opts->dist == DIST_CAUCHY || opts->dist == DIST_STUDENT_T) &&
		((opts->location_set && (opts->location.e < -1000000 || opts->location.e > 20)) ||
		 (opts->scale_set && (opts->scale.m <= 0 || opts->scale.e < -20 || opts->scale.e > 20)) ||
		 (opts->shape_set && (opts->shape.m <= 0 || opts->shape.e < 0 || opts->shape.e > 20)))) {
		print_error("Cauchy or Student-t parameters are outside the supported domain"); return 1;
	}
	if (opts->lambda_set && opts->dist != DIST_POISSON) {
		print_error("--lambda requires --poisson");
		return 1;
	}
	if (opts->probability_set && opts->dist != DIST_GEOMETRIC && opts->dist != DIST_BINOMIAL) {
		print_error("--probability requires --geometric or --binomial"); return 1;
	}
	if (opts->dist == DIST_GEOMETRIC && opts->probability_set && opts->probability.m == 0) {
		print_error("--probability must be in (0,1] using decimal, scientific, or 2^N syntax"); return 1;
	}
	if (opts->dist == DIST_POISSON && opts->lambda_set && opts->mean_set) {
		print_error("--lambda and --mean are aliases; specify only one");
		return 1;
	}
	if (opts->alpha_set && opts->dist != DIST_BETA) {
		print_error("--alpha requires --beta");
		return 1;
	}
	if (opts->force_true_random && opts->deterministic) {
		print_error("--true-random cannot be combined with --deterministic, --seed, or " RANDOM_CLI_DETERMINISTIC_NAME);
		return 1;
	}
	if (opts->dist == DIST_POISSON && opts->mean_set && opts->mean.m <= 0) {
		print_error("--mean must be positive for --poisson (it is the rate parameter)");
		return 1;
	}
	const char *env_seed = getenv(RANDOM_CLI_SEED_ENV);
	if (!opts->force_true_random && !opts->deterministic && env_seed != NULL && *env_seed != '\0') {
		opts->deterministic = true;
	}
	return 0;
}

static int entropy_open(entropy_source *source, const char *path, bool no_wait)
{
	memset(source, 0, sizeof(*source));
	source->no_wait = no_wait;
	if (path != NULL) {
		source->file = fopen(path, "rb");
		source->explicit_file = true;
		if (source->file == NULL) {
			snprintf(source->error, sizeof(source->error),
				"source could not be opened: %s", strerror(errno));
			return 1;
		}
	}
#if !RANDOMZ_ENTROPY_BACKEND_GETRANDOM
	if (no_wait && path == NULL) {
		snprintf(source->error, sizeof(source->error),
			"--no-wait is supported only by a getrandom backend");
		return 1;
	}
#endif
	return 0;
}

static int entropy_file_fill(entropy_source *source, uint8_t *out, size_t count)
{
	size_t offset = 0;
	while (offset < count) {
		size_t got = fread(out + offset, 1, count - offset, source->file);
		if (got == 0) {
			if (ferror(source->file)) {
				snprintf(source->error, sizeof(source->error),
					"source read failed: %s", strerror(errno));
			} else {
				snprintf(source->error, sizeof(source->error),
					"source reached EOF before %zu bytes were read", count);
			}
			return 1;
		}
		offset += got;
	}
	return 0;
}

#if RANDOMZ_ENTROPY_BACKEND_GETRANDOM || RANDOMZ_ENTROPY_BACKEND_GETENTROPY
static int entropy_device_fallback(entropy_source *source, uint8_t *out, size_t count)
{
	if (source->file == NULL) source->file = fopen("/dev/urandom", "rb");
	if (source->file == NULL) {
		snprintf(source->error, sizeof(source->error),
			"fallback /dev/urandom could not be opened: %s", strerror(errno));
		return 1;
	}
	return entropy_file_fill(source, out, count);
}
#endif

static int entropy_fill(void *context, uint8_t *out, size_t count)
{
	entropy_source *source = context;
	if (source->explicit_file) return entropy_file_fill(source, out, count);
	if (count == 0) return 0;

#if RANDOMZ_ENTROPY_BACKEND_BCRYPT
	NTSTATUS status = BCryptGenRandom(NULL, out, (ULONG)count,
		BCRYPT_USE_SYSTEM_PREFERRED_RNG);
	if (status != 0) {
		snprintf(source->error, sizeof(source->error),
			"BCryptGenRandom failed with status %ld", (long)status);
		return 1;
	}
	return 0;
#elif RANDOMZ_ENTROPY_BACKEND_ARC4RANDOM
	arc4random_buf(out, count);
	return 0;
#elif RANDOMZ_ENTROPY_BACKEND_GETRANDOM
	size_t offset = 0;
	while (offset < count) {
		ssize_t got = getrandom(out + offset, count - offset,
			source->no_wait ? GRND_NONBLOCK : 0);
		if (got > 0) {
			offset += (size_t)got;
			continue;
		}
		if (got == 0) {
			snprintf(source->error, sizeof(source->error), "getrandom returned zero bytes");
			return 1;
		}
		if (errno == EINTR) continue;
		if (errno == ENOSYS) {
			if (source->no_wait) {
				snprintf(source->error, sizeof(source->error),
					"getrandom is unavailable and --no-wait was requested");
				return 1;
			}
			return entropy_device_fallback(source, out + offset, count - offset);
		}
		if (source->no_wait && errno == EAGAIN) {
			snprintf(source->error, sizeof(source->error),
				"pool is not initialized and --no-wait was requested");
			return 1;
		}
		snprintf(source->error, sizeof(source->error),
			"getrandom failed: %s", strerror(errno));
		return 1;
	}
	return 0;
#elif RANDOMZ_ENTROPY_BACKEND_GETENTROPY
	size_t offset = 0;
	while (offset < count) {
		size_t part = count - offset;
		if (part > 256) part = 256;
		if (getentropy(out + offset, part) == 0) {
			offset += part;
			continue;
		}
		if (errno == EINTR) continue;
		if (errno == ENOSYS) return entropy_device_fallback(source, out + offset, count - offset);
		snprintf(source->error, sizeof(source->error),
			"getentropy failed: %s", strerror(errno));
		return 1;
	}
	return 0;
#else
#error "unhandled randomz entropy backend"
#endif
}

static int drbg_fill_callback(void *context, uint8_t *out, size_t count)
{
	return randomz_buffered_drbg_fill(context, out, count);
}

#if RANDOM_CLI_DICE
static int dice_seed_from_io(options *opts, uint8_t seed[32])
{
	if (randomz_dice_min_bits(opts->dice_rolls, opts->dice_sides, opts->dice_unordered, &opts->dice_bits) != RANDOMZ_OK) {
		print_error("invalid dice shape"); return 1;
	}
	if (opts->dice_only && opts->dice_bits < 256) {
		print_error("--dice-only requires at least 256 nominal min-entropy bits"); return 1;
	}
	const size_t limit = (size_t)opts->dice_rolls * 11 + 4096;
	uint8_t *text = malloc(limit + 1);
	if (!text) { print_error("could not allocate dice transcript storage"); return 1; }
	uint32_t rolls[RANDOMZ_DICE_MAX_ROLLS];
	uint8_t os_bytes[32];
	size_t length = 0;
	int result = 1;
	const char *read_error = dice_transcript(opts->dice_source, opts->dice_rolls, opts->dice_sides, text, limit, &length);
	if (read_error) { print_error(read_error); goto clear; }
	if (randomz_dice_parse_transcript(text, length, opts->dice_sides, rolls, opts->dice_rolls) != RANDOMZ_OK) {
		print_error("invalid dice transcript (count or face out of range)"); goto clear;
	}
	if (!opts->dice_only) {
		entropy_source supplemental = {0};
		int failed = entropy_open(&supplemental, opts->random_source, opts->no_wait);
		if (!failed) failed = entropy_fill(&supplemental, os_bytes, sizeof(os_bytes));
		if (supplemental.file) fclose(supplemental.file);
		if (failed) { print_errorf("entropy %s", supplemental.error); goto clear; }
	}
	const uint8_t mode = (uint8_t)((opts->dice_only ? 3 : 1) + (opts->dice_unordered ? 1 : 0));
	if (randomz_dice_seed(mode, opts->dice_sides, rolls, opts->dice_rolls, opts->dice_only ? NULL : os_bytes,
		seed, &opts->dice_bits) != RANDOMZ_OK) {
		print_error("could not derive dice seed"); goto clear;
	}
	result = 0;
clear:
	dice_wipe(rolls, sizeof(rolls));
	dice_wipe(os_bytes, sizeof(os_bytes));
	dice_wipe(text, limit + 1);
	free(text);
	return result;
}
#endif

/* Process-owned resource: scrub both the key and prefetched bytes on exit. */
static randomz_buffered_drbg deterministic_state;
static void cleanup_deterministic_state(void)
{
	randomz_buffered_drbg_zeroize(&deterministic_state);
}

static int entropy_rng_fill(void *context, uint8_t *out, size_t count)
{
	return entropy_fill(context, out, count) == 0 ? RANDOMZ_OK : RANDOMZ_ENTROPY_ERROR;
}

static int rng_failure(int status)
{
	if (status == RANDOMZ_ENTROPY_ERROR && active_entropy != NULL) {
		print_errorf("entropy %s",
			active_entropy->error[0] == '\0' ? "source failed" : active_entropy->error);
	} else {
		print_errorf("RNG core failed with status %d", status);
	}
	return 1;
}

static int rng_range(rng_source *source, int64_t start, int64_t end, int64_t *out)
{
	int status = randomz_range(source->fill, source->context, start, end, out);
	return status;
}

static randomz_fixed fixed_integer(int64_t value)
{
	return randomz_fixed_from_int(value);
}

static int generate_value(const options *opts, rng_source *source,
	int64_t start, int64_t end, generated_value *value)
{
	int status;
	value->is_fixed = false;
	switch (opts->dist) {
	case DIST_GEOMETRIC:
		return RANDOMZ_INVALID_ARGUMENT; /* Wide counts use emit_geometric. */
	case DIST_EXPONENTIAL:
		value->is_fixed = true;
		return randomz_exponential(source->fill, source->context,
			opts->rate_set ? opts->rate : fixed_integer(1), &value->fixed);
	case DIST_POISSON:
		return randomz_poisson(source->fill, source->context,
			opts->lambda_set ? opts->lambda :
			(opts->mean_set ? opts->mean : fixed_integer(1)), &value->integer);
	case DIST_LOG_NORMAL:
		value->is_fixed = true;
		return randomz_log_normal(source->fill, source->context,
			opts->mean_set ? opts->mean : fixed_integer(0),
			opts->stddev_set ? opts->stddev : fixed_integer(1), &value->fixed);
	case DIST_BETA:
		value->is_fixed = true;
		return randomz_beta(source->fill, source->context,
			opts->alpha_set ? opts->alpha : fixed_integer(2),
			opts->beta_set ? opts->beta : fixed_integer(2), &value->fixed);
	case DIST_GAMMA:
		value->is_fixed = true;
		return randomz_gamma(source->fill, source->context,
			opts->shape_set ? opts->shape : fixed_integer(2),
			opts->rate_set ? opts->rate : fixed_integer(1), &value->fixed);
	case DIST_WEIBULL:
		value->is_fixed = true;
		return randomz_weibull(source->fill, source->context,
			opts->shape_set ? opts->shape : fixed_integer(2),
			opts->scale_set ? opts->scale : fixed_integer(1), &value->fixed);
	case DIST_PARETO:
		value->is_fixed = true;
		return randomz_pareto(source->fill, source->context,
			opts->shape_set ? opts->shape : fixed_integer(2),
			opts->scale_set ? opts->scale : fixed_integer(1), &value->fixed);
	case DIST_ZIPF:
		return randomz_zipf(source->fill, source->context, &opts->zipf_plan, &value->integer);
	case DIST_EDGE_BIASED:
		return randomz_edge_biased(source->fill, source->context, &opts->edge_plan, &value->integer);
	case DIST_LOG_UNIFORM:
		return randomz_log_uniform(source->fill, source->context, start, end, &value->integer);
	case DIST_BINOMIAL: {
		randomz_fixed probability = { INT64_C(4611686018427387904), -1 };
		if (opts->probability_set) probability = opts->probability;
		return randomz_binomial(source->fill, source->context,
			opts->trials_set ? opts->trials : 10, probability, &value->integer);
	}
	case DIST_CAUCHY:
		value->is_fixed = true;
		return randomz_cauchy(source->fill, source->context,
			opts->location_set ? opts->location : fixed_integer(0),
			opts->scale_set ? opts->scale : fixed_integer(1), &value->fixed);
	case DIST_STUDENT_T:
		value->is_fixed = true;
		return randomz_student_t(source->fill, source->context,
			opts->shape_set ? opts->shape : fixed_integer(5),
			opts->scale_set ? opts->scale : fixed_integer(1),
			fixed_integer(0), &value->fixed);
	case DIST_NORMAL:
		if (opts->mean_set || opts->stddev_set) {
			randomz_fixed output;
			status = randomz_normal(source->fill, source->context,
				opts->mean_set ? opts->mean : fixed_integer(0),
				opts->stddev_set ? opts->stddev : fixed_integer(1), &output);
			if (status != RANDOMZ_OK) return status;
			return randomz_fixed_to_int_round(output, &value->integer);
		}
		return randomz_normal_int(source->fill, source->context, start, end,
			&value->integer);
	case DIST_UNIFORM:
	default:
		return rng_range(source, start, end, &value->integer);
	}
}

static char *trim_in_place(char *text)
{
	while (*text != '\0' && isspace((unsigned char)*text)) text++;
	char *end = text + strlen(text);
	while (end > text && isspace((unsigned char)end[-1])) end--;
	*end = '\0';
	return text;
}

static char *read_stdin_all(size_t *out_length)
{
	size_t length = 0;
	size_t capacity = 4096;
	char *buffer = malloc(capacity + 1);
	if (buffer == NULL) return NULL;
	while (true) {
		if (length == capacity) {
			if (capacity > SIZE_MAX / 2) { free(buffer); return NULL; }
			capacity *= 2;
			char *grown = realloc(buffer, capacity + 1);
			if (grown == NULL) { free(buffer); return NULL; }
			buffer = grown;
		}
		size_t got = fread(buffer + length, 1, capacity - length, stdin);
		length += got;
		if (got == 0) break;
	}
	if (ferror(stdin)) { free(buffer); return NULL; }
	buffer[length] = '\0';
	*out_length = length;
	return buffer;
}

static bool delimiter_contains(const char *delimiter, char c)
{
	return strchr(delimiter, c) != NULL;
}

static item_list read_items(const char *delimiter)
{
	item_list list = {0};
	list.storage = read_stdin_all(&list.storage_length);
	if (list.storage == NULL) return list;
	if (*delimiter == '\0') {
		if (list.storage_length == 0) return list;
		list.items = malloc(list.storage_length * sizeof(*list.items));
		if (list.items == NULL) {
			free(list.storage);
			list.storage = NULL;
			return list;
		}
		list.count = list.storage_length;
		for (size_t index = 0; index < list.count; ++index) {
			list.items[index].data = list.storage + index;
			list.items[index].length = 1;
		}
		return list;
	}
	char *content = trim_in_place(list.storage);
	if (*content == '\0') return list;

	size_t capacity = 16;
	list.items = malloc(capacity * sizeof(*list.items));
	if (list.items == NULL) {
		free(list.storage);
		list.storage = NULL;
		return list;
	}
	char *cursor = content;
	while (*cursor != '\0') {
		while (*cursor != '\0' && (strcmp(delimiter, "\n") == 0
				? *cursor == '\n' : delimiter_contains(delimiter, *cursor))) cursor++;
		if (*cursor == '\0') break;
		char *start = cursor;
		while (*cursor != '\0' && !(strcmp(delimiter, "\n") == 0
				? *cursor == '\n' : delimiter_contains(delimiter, *cursor))) cursor++;
		if (*cursor != '\0') {
			if (strcmp(delimiter, "\n") == 0 && cursor > start && cursor[-1] == '\r')
				cursor[-1] = '\0';
			*cursor++ = '\0';
		} else if (strcmp(delimiter, "\n") == 0 && cursor > start && cursor[-1] == '\r') {
			cursor[-1] = '\0';
		}
		if (strcmp(delimiter, "\n") != 0) start = trim_in_place(start);
		if (*start == '\0') continue;
		if (list.count == capacity) {
			capacity *= 2;
			item_span *grown = realloc(list.items, capacity * sizeof(*list.items));
			if (grown == NULL) {
				free(list.items);
				free(list.storage);
				list.items = NULL;
				list.storage = NULL;
				list.count = 0;
				return list;
			}
			list.items = grown;
		}
		list.items[list.count].data = start;
		list.items[list.count].length = strlen(start);
		list.count++;
	}
	return list;
}

static void free_items(item_list *list)
{
	free(list->items);
	free(list->storage);
}

static int handle_stdin_operation(const options *opts, rng_source *source)
{
	if (opts->weighted && *opts->delimiter == '\0') {
		print_error("--weighted does not support an empty delimiter");
		return 1;
	}
	item_list list = read_items(opts->delimiter);
	if (list.storage == NULL || (list.count > 0 && list.items == NULL)) {
		free_items(&list);
		print_error("could not read stdin");
		return 1;
	}
	if (list.count == 0) {
		free_items(&list);
		if (opts->choose) print_error("no items to choose from");
		else if (opts->shuffle) print_error("no items to shuffle");
		else print_error("no items for weighted selection");
		return 1;
	}

	int status = RANDOMZ_OK;
	if (opts->choose) {
		int64_t index;
		status = rng_range(source, 1, (int64_t)list.count, &index);
		if (status == RANDOMZ_OK) {
			item_span item = list.items[index - 1];
			fwrite(item.data, 1, item.length, stdout);
			fputc('\n', stdout);
		}
	} else if (opts->shuffle) {
#if RANDOM_CLI_CORE_SELECTION
		int64_t *indices = list.count <= SIZE_MAX / sizeof(*indices) ?
			malloc(list.count * sizeof(*indices)) : NULL;
		size_t written = 0;
		status = indices == NULL ? RANDOMZ_BUFFER_TOO_SMALL :
			random_cli_shuffle_indices(source->fill, source->context,
				indices, list.count, &written);
#else
		for (size_t i = list.count; i > 1 && status == RANDOMZ_OK; --i) {
			int64_t index;
			status = rng_range(source, 1, (int64_t)i, &index);
			if (status == RANDOMZ_OK) {
				item_span temporary = list.items[i - 1];
				list.items[i - 1] = list.items[index - 1];
				list.items[index - 1] = temporary;
			}
		}
#endif
		if (status == RANDOMZ_OK) {
			for (size_t i = 0; i < list.count; ++i) {
				if (i > 0) fputs(opts->delimiter, stdout);
				item_span item = list.items[
#if RANDOM_CLI_CORE_SELECTION
					indices[i]
#else
					i
#endif
				];
				fwrite(item.data, 1, item.length, stdout);
			}
			fputc('\n', stdout);
		}
#if RANDOM_CLI_CORE_SELECTION
		free(indices);
#endif
	} else {
		int64_t *weights = calloc(list.count, sizeof(*weights));
		int64_t total = 0;
		if (weights == NULL) status = RANDOMZ_BUFFER_TOO_SMALL;
		for (size_t i = 0; i < list.count && status == RANDOMZ_OK; ++i) {
			char *colon = strrchr(list.items[i].data, ':');
			if (colon == NULL || colon == list.items[i].data || colon[1] == '\0') {
				print_errorf("weighted item must be in format 'value:weight', got: %s", list.items[i].data);
				status = RANDOMZ_INVALID_ARGUMENT;
				break;
			}
			for (char *p = colon + 1; *p != '\0'; ++p) if (!isdigit((unsigned char)*p)) {
				status = RANDOMZ_INVALID_ARGUMENT;
				break;
			}
			if (status != RANDOMZ_OK) {
				print_errorf("weighted item must be in format 'value:weight', got: %s", list.items[i].data);
				break;
			}
			if (parse_safe_int(colon + 1, &weights[i]) != RANDOMZ_OK) {
				print_errorf("weighted item weight is out of range (must be a whole number no larger than 2^53): %s", list.items[i].data);
				status = RANDOMZ_INVALID_ARGUMENT;
				break;
			}
			if (random_cli_weight_add(total, weights[i], &total) != RANDOMZ_OK) {
				print_error("total weighted-item weight must be no larger than 2^53");
				status = RANDOMZ_INVALID_ARGUMENT;
				break;
			}
			*colon = '\0';
			list.items[i].length = (size_t)(colon - list.items[i].data);
		}
		uint8_t reason = 0;
		if (status == RANDOMZ_OK) {
			status = random_cli_weighted_total(weights, list.count, &total, &reason);
			if (reason == 2) print_error("total weighted-item weight must be no larger than 2^53");
			else if (reason == 3) print_error("total weighted-item weight must be positive");
		}
		if (status == RANDOMZ_OK) {
			int64_t index;
			status = random_cli_weighted_index(source->fill, source->context,
				weights, list.count, &index, &reason);
			if (status == RANDOMZ_OK) {
				item_span item = list.items[index];
				fwrite(item.data, 1, item.length, stdout);
				fputc('\n', stdout);
			}
		}
		free(weights);
	}
	free_items(&list);
	if (status == RANDOMZ_OK) {
		if (fflush(stdout) == EOF || ferror(stdout)) {
			print_error("stdout write failed");
			return 1;
		}
		return 0;
	}
	if (status == RANDOMZ_INVALID_ARGUMENT) return 1;
	return rng_failure(status);
}

static int format_fixed(randomz_fixed value, size_t places, char *buffer, size_t capacity)
{
	size_t written = 0;
	int status = randomz_fixed_format(value, places, buffer, capacity - 1, &written);
	if (status != RANDOMZ_OK) return status;
	buffer[written] = '\0';
	return RANDOMZ_OK;
}

static int value_byte(const generated_value *value, uint8_t *out)
{
	int64_t integer = value->integer;
	if (value->is_fixed) {
		int status = randomz_fixed_to_int_trunc(value->fixed, &integer);
		if (status != RANDOMZ_OK) return status;
	}
	int64_t reduced = integer % 256;
	if (reduced < 0) reduced += 256;
	*out = (uint8_t)reduced;
	return RANDOMZ_OK;
}

typedef int (*byte_producer)(void *context, uint8_t *out, size_t count);

typedef struct sampled_binary {
	const options *opts;
	rng_source *source;
	int64_t start;
	int64_t end;
} sampled_binary;

#define NORMAL_BATCH_VALUES 256

static bool uses_range_normal(const options *opts)
{
	return opts->dist == DIST_NORMAL && !opts->mean_set && !opts->stddev_set;
}

static int sampled_binary_fill(void *context, uint8_t *out, size_t count)
{
	sampled_binary *sampled = context;
	if (uses_range_normal(sampled->opts)) {
		int64_t values[NORMAL_BATCH_VALUES];
		for (size_t i = 0; i < count;) {
			size_t take = count - i;
			if (take > NORMAL_BATCH_VALUES) take = NORMAL_BATCH_VALUES;
			size_t written = 0;
			int status = randomz_normal_int_batch(sampled->source->fill,
				sampled->source->context, sampled->start, sampled->end,
				values, take, &written, RANDOMZ_BATCH_AUTO);
			if (status != RANDOMZ_OK) return status;
			for (size_t j = 0; j < written; ++j) out[i+j] = (uint8_t)values[j];
			i += written;
		}
		return RANDOMZ_OK;
	}
	for (size_t i = 0; i < count; ++i) {
		generated_value value;
		int status = generate_value(sampled->opts, sampled->source,
			sampled->start, sampled->end, &value);
		if (status != RANDOMZ_OK) return status;
		status = value_byte(&value, &out[i]);
		if (status != RANDOMZ_OK) return status;
	}
	return RANDOMZ_OK;
}

static int direct_binary_fill(void *context, uint8_t *out, size_t count)
{
	rng_source *source = context;
	return source->fill(source->context, out, count) == 0 ? RANDOMZ_OK : RANDOMZ_ENTROPY_ERROR;
}

static const char base64_alphabet[] =
	"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static int stdout_failure(void)
{
	int error = errno;
	if (error == EPIPE) return OUTPUT_CLOSED;
	print_error("stdout write failed");
	return 1;
}

static int emit_binary(const options *opts, byte_producer producer, void *context, uint64_t count,
	bool hex_output, bool base64_output)
{
	if (!opts->unbounded && opts->deterministic && producer == direct_binary_fill &&
		count > RANDOMZ_MAX_EXACT_POSITION - deterministic_state.state.position)
		return rng_failure(RANDOMZ_POSITION_OVERFLOW);
	uint8_t *buffer = malloc(STREAM_CHUNK + 3);
	if (buffer == NULL) { print_error("could not allocate output buffer"); return 1; }
	uint64_t remaining = count;
	uint8_t carry[3];
	size_t carry_count = 0;
	int result = 0;
	while (opts->unbounded || remaining > 0) {
		size_t chunk = opts->unbounded || remaining > STREAM_CHUNK ? STREAM_CHUNK : (size_t)remaining;
		/* Bound sampled first-output latency without changing draw order. */
		if (opts->unbounded && producer == sampled_binary_fill) chunk = SAMPLED_STREAM_CHUNK;
		if (opts->unbounded && opts->deterministic && producer == direct_binary_fill) {
			uint64_t available = UINT64_C(9007199254740992) - deterministic_state.state.position;
			if (available > 0 && available < chunk) chunk = (size_t)available;
		}
		int status = producer(context, buffer, chunk);
		if (status != RANDOMZ_OK) { result = rng_failure(status); break; }
		if (!opts->unbounded) remaining -= chunk;
		if (base64_output) {
			size_t i = 0;
			if (carry_count > 0) {
				while (carry_count < 3 && i < chunk) carry[carry_count++] = buffer[i++];
				if (carry_count == 3) {
					uint32_t word = ((uint32_t)carry[0] << 16) |
						((uint32_t)carry[1] << 8) | carry[2];
					putchar(base64_alphabet[(word >> 18) & 63]);
					putchar(base64_alphabet[(word >> 12) & 63]);
					putchar(base64_alphabet[(word >> 6) & 63]);
					putchar(base64_alphabet[word & 63]);
					carry_count = 0;
				}
			}
			for (; i + 3 <= chunk; i += 3) {
				uint32_t word = ((uint32_t)buffer[i] << 16) |
					((uint32_t)buffer[i + 1] << 8) | buffer[i + 2];
				putchar(base64_alphabet[(word >> 18) & 63]);
				putchar(base64_alphabet[(word >> 12) & 63]);
				putchar(base64_alphabet[(word >> 6) & 63]);
				putchar(base64_alphabet[word & 63]);
			}
			while (i < chunk) carry[carry_count++] = buffer[i++];
		} else if (hex_output) {
			static const char hex[] = "0123456789abcdef";
			for (size_t i = 0; i < chunk; ++i) {
				putchar(hex[buffer[i] >> 4]);
				putchar(hex[buffer[i] & 15]);
			}
		} else if (fwrite(buffer, 1, chunk, stdout) != chunk) {
			result = stdout_failure();
			break;
		}
		if (ferror(stdout) || (opts->unbounded && fflush(stdout) == EOF)) {
			result = stdout_failure();
			break;
		}
	}
	if (result == 0 && base64_output) {
		if (carry_count == 1) {
			uint32_t word = (uint32_t)carry[0] << 16;
			putchar(base64_alphabet[(word >> 18) & 63]);
			putchar(base64_alphabet[(word >> 12) & 63]);
			putchar('='); putchar('=');
		} else if (carry_count == 2) {
			uint32_t word = ((uint32_t)carry[0] << 16) | ((uint32_t)carry[1] << 8);
			putchar(base64_alphabet[(word >> 18) & 63]);
			putchar(base64_alphabet[(word >> 12) & 63]);
			putchar(base64_alphabet[(word >> 6) & 63]);
			putchar('=');
		}
		putchar('\n');
	} else if (result == 0 && hex_output) {
		putchar('\n');
	}
	free(buffer);
	if (result == 0 && (fflush(stdout) == EOF || ferror(stdout))) {
		result = stdout_failure();
	}
	return result;
}

static int emit_text(const options *opts, rng_source *source,
	int64_t start, int64_t end, uint64_t count)
{
	char formatted[RANDOMZ_FIXED_STRING_BYTES];
	int64_t batch[NORMAL_BATCH_VALUES];
	size_t batch_count = 0, batch_index = 0;
	int batch_status = RANDOMZ_OK;
	bool first = true;
	for (uint64_t i = 0; opts->unbounded || i < count; i += !opts->unbounded) {
		generated_value value;
		int status;
		if (uses_range_normal(opts)) {
			if (batch_index == batch_count) {
				if (batch_status != RANDOMZ_OK) return rng_failure(batch_status);
				size_t take = opts->unbounded || count - i > NORMAL_BATCH_VALUES ? NORMAL_BATCH_VALUES : (size_t)(count - i);
				batch_status = randomz_normal_int_batch(source->fill, source->context,
					start, end, batch, take, &batch_count, RANDOMZ_BATCH_AUTO);
				batch_index = 0;
				if (batch_count == 0 && batch_status != RANDOMZ_OK) return rng_failure(batch_status);
			}
			value.is_fixed = false;
			value.integer = batch[batch_index++];
			status = RANDOMZ_OK;
		} else {
			status = generate_value(opts, source, start, end, &value);
		}
		if (status != RANDOMZ_OK) return rng_failure(status);
		if (!first && strcmp(opts->delimiter, "\n") != 0) fputs(opts->delimiter, stdout);
		if (opts->hex_output && !value.is_fixed) {
			printf("%" PRIx64, (uint64_t)value.integer);
		} else if (value.is_fixed) {
			status = format_fixed(value.fixed, opts->precision, formatted, sizeof(formatted));
			if (status != RANDOMZ_OK) return rng_failure(status);
			fputs(formatted, stdout);
		} else {
			printf("%" PRId64, value.integer);
		}
		if (strcmp(opts->delimiter, "\n") == 0) putchar('\n');
		first = false;
		if (ferror(stdout) || (opts->unbounded && fflush(stdout) == EOF)) {
			return stdout_failure();
		}
	}
	if (strcmp(opts->delimiter, "\n") != 0) putchar('\n');
	if (fflush(stdout) == EOF || ferror(stdout)) {
		return stdout_failure();
	}
	return 0;
}

/* Allocation and transport only: sampling and wide-integer formatting both
 * dogfood the public Zig C ABI. Never retry a failed sample by resampling. */
static int emit_geometric(const options *opts, rng_source *source, uint64_t count)
{
	randomz_fixed p = opts->probability;
	if (!opts->probability_set && randomz_geometric_probability_parse("0.5", 3, &p) != RANDOMZ_OK)
		return rng_failure(RANDOMZ_INVALID_ARGUMENT);
	size_t capacity = (size_t)(-(int64_t)p.e + 7) / 8 + 256;
	uint8_t *encoded = malloc(capacity);
	uint32_t *scratch = malloc(capacity * sizeof(*scratch));
	char *text = malloc(capacity * 3);
	if (encoded == NULL || scratch == NULL || text == NULL) {
		free(encoded); free(scratch); free(text);
		print_error("could not allocate geometric output buffers"); return 1;
	}
	uint8_t carry[3];
	size_t carry_count = 0;
	bool first = true;
	int result = 0;
	for (uint64_t i = 0; opts->unbounded || i < count; i += !opts->unbounded) {
		size_t written = 0;
		int status = randomz_geometric(source->fill, source->context, p, encoded, capacity, &written);
		if (status != RANDOMZ_OK) { result = rng_failure(status); break; }
		if (!opts->binary_output) {
			size_t length = 0;
			status = randomz_count_format(encoded, written, opts->hex_output ? 16 : 10,
				scratch, capacity, text, capacity * 3, &length);
			if (status != RANDOMZ_OK) { result = rng_failure(status); break; }
			if (!first && strcmp(opts->delimiter, "\n") != 0) fputs(opts->delimiter, stdout);
			if (fwrite(text, 1, length, stdout) != length) { result = stdout_failure(); break; }
			if (strcmp(opts->delimiter, "\n") == 0) putchar('\n');
		} else if (opts->base64_output) {
			for (size_t byte = 0; byte < written; ++byte) {
				carry[carry_count++] = encoded[byte];
				if (carry_count == 3) {
					uint32_t word = ((uint32_t)carry[0] << 16) | ((uint32_t)carry[1] << 8) | carry[2];
					putchar(base64_alphabet[(word >> 18) & 63]); putchar(base64_alphabet[(word >> 12) & 63]);
					putchar(base64_alphabet[(word >> 6) & 63]); putchar(base64_alphabet[word & 63]);
					carry_count = 0;
				}
			}
		} else if (opts->hex_output) {
			static const char hex[] = "0123456789abcdef";
			for (size_t byte = 0; byte < written; ++byte) {
				putchar(hex[encoded[byte] >> 4]); putchar(hex[encoded[byte] & 15]);
			}
		} else if (fwrite(encoded, 1, written, stdout) != written) { result = stdout_failure(); break; }
		first = false;
		if (ferror(stdout) || (opts->unbounded && fflush(stdout) == EOF)) { result = stdout_failure(); break; }
	}
	if (result == 0 && opts->binary_output && opts->base64_output && carry_count != 0) {
		uint32_t word = (uint32_t)carry[0] << 16;
		if (carry_count == 2) word |= (uint32_t)carry[1] << 8;
		putchar(base64_alphabet[(word >> 18) & 63]); putchar(base64_alphabet[(word >> 12) & 63]);
		putchar(carry_count == 2 ? base64_alphabet[(word >> 6) & 63] : '='); putchar('=');
	}
	if (result == 0 && (opts->binary_output ? opts->hex_output || opts->base64_output : strcmp(opts->delimiter, "\n") != 0))
		putchar('\n');
	free(encoded); free(scratch); free(text);
	if (result == 0 && (fflush(stdout) == EOF || ferror(stdout))) result = stdout_failure();
	return result;
}

static int write_arg_string(FILE *stream, bool *first, const char *key, const char *value)
{
	if (!*first && fputc(',', stream) == EOF) return 1;
	*first = false;
	return state_json_write_string(stream, key) || fputc(':', stream) == EOF ||
		state_json_write_string(stream, value);
}

static const char *distribution_name(distribution dist)
{
	switch (dist) {
	case DIST_NORMAL: return "normal";
	case DIST_EXPONENTIAL: return "exponential";
	case DIST_POISSON: return "poisson";
	case DIST_GEOMETRIC: return "geometric";
	case DIST_LOG_NORMAL: return "log-normal";
	case DIST_BETA: return "beta";
	case DIST_GAMMA: return "gamma";
	case DIST_WEIBULL: return "weibull";
	case DIST_PARETO: return "pareto";
	case DIST_ZIPF: return "zipf";
	case DIST_BINOMIAL: return "binomial";
	case DIST_CAUCHY: return "cauchy";
	case DIST_STUDENT_T: return "student-t";
	case DIST_EDGE_BIASED: return "edge-biased";
	case DIST_LOG_UNIFORM: return "log-uniform";
	case DIST_UNIFORM:
	default: return "uniform";
	}
}

static int write_metadata(const options *opts, const randomz_drbg *drbg,
	int64_t start, int64_t end, uint64_t count, bool has_bounds)
{
	if (drbg == NULL && !default_range_notice && debug_warning == NULL) return 0;
	FILE *stream = opts->state_stdout ? stdout : stderr;
	static const char hex[] = "0123456789abcdef";
	if (drbg != NULL) {
		fputs("{\"sv\":3,\"rv\":\"" RANDOMZ_VERSION "\",\"seed\":\"0x", stream);
		for (size_t i = 0; i < 32; ++i) {
			fputc(hex[opts->seed[i] >> 4], stream);
			fputc(hex[opts->seed[i] & 15], stream);
		}
		fprintf(stream, "\",\"next_pos\":\"%" PRIu64 "\",\"args\":{", drbg->position);
		bool first = true;
		if (opts->choose || opts->shuffle || opts->weighted) {
			const char *operation = opts->choose ? "choose" : (opts->shuffle ? "shuffle" : "weighted");
			if (write_arg_string(stream, &first, "op", operation) ||
				write_arg_string(stream, &first, "delim", opts->delimiter)) return 1;
		} else if (has_bounds) {
			char number[96];
			if (write_arg_string(stream, &first, "distribution", distribution_name(opts->dist))) return 1;
			bool range_scaled = range_distribution(opts->dist) &&
				!(opts->dist == DIST_NORMAL && (opts->mean_set || opts->stddev_set));
			if (range_scaled) {
				snprintf(number, sizeof(number), "%" PRId64 "..%" PRId64, start, end);
				if (write_arg_string(stream, &first, "range", number)) return 1;
			}
			snprintf(number, sizeof(number), "%" PRIu64, count);
			if (write_arg_string(stream, &first, "count", number)) return 1;
			if (opts->dist == DIST_NORMAL && !range_scaled) {
				if (write_arg_string(stream, &first, "mean", opts->mean_text != NULL ? opts->mean_text : "0") ||
					write_arg_string(stream, &first, "stddev", opts->stddev_text != NULL ? opts->stddev_text : "1")) return 1;
			} else if (opts->dist == DIST_EXPONENTIAL) {
				if (write_arg_string(stream, &first, "rate", opts->rate_text != NULL ? opts->rate_text : "1")) return 1;
			} else if (opts->dist == DIST_POISSON) {
				const char *lambda = opts->lambda_text != NULL ? opts->lambda_text :
					(opts->mean_text != NULL ? opts->mean_text : "1");
				if (write_arg_string(stream, &first, "lambda", lambda)) return 1;
			} else if (opts->dist == DIST_GEOMETRIC) {
				if (write_arg_string(stream, &first, "p", opts->probability_text != NULL ? opts->probability_text : "0.5")) return 1;
			} else if (opts->dist == DIST_LOG_NORMAL) {
				if (write_arg_string(stream, &first, "mean", opts->mean_text != NULL ? opts->mean_text : "0") ||
					write_arg_string(stream, &first, "stddev", opts->stddev_text != NULL ? opts->stddev_text : "1")) return 1;
			} else if (opts->dist == DIST_BETA) {
				if (write_arg_string(stream, &first, "alpha", opts->alpha_text != NULL ? opts->alpha_text : "2") ||
					write_arg_string(stream, &first, "beta", opts->beta_text != NULL ? opts->beta_text : "2")) return 1;
			} else if (opts->dist == DIST_GAMMA) {
				if (write_arg_string(stream, &first, "shape", opts->shape_text != NULL ? opts->shape_text : "2") ||
					write_arg_string(stream, &first, "rate", opts->rate_text != NULL ? opts->rate_text : "1")) return 1;
			} else if (opts->dist == DIST_WEIBULL || opts->dist == DIST_PARETO) {
				if (write_arg_string(stream, &first, "shape", opts->shape_text != NULL ? opts->shape_text : "2") ||
					write_arg_string(stream, &first, "scale", opts->scale_text != NULL ? opts->scale_text : "1")) return 1;
			} else if (opts->dist == DIST_ZIPF) {
				snprintf(number, sizeof(number), "%" PRIu32, opts->ranks_set ? opts->ranks : UINT32_C(1000));
				if (write_arg_string(stream, &first, "shape", opts->shape_text != NULL ? opts->shape_text : "1") ||
					write_arg_string(stream, &first, "ranks", number)) return 1;
			} else if (opts->dist == DIST_BINOMIAL) {
				snprintf(number, sizeof(number), "%" PRIu32, opts->trials_set ? opts->trials : UINT32_C(10));
				if (write_arg_string(stream, &first, "trials", number) ||
					write_arg_string(stream, &first, "p", opts->probability_text != NULL ? opts->probability_text : "0.5")) return 1;
			} else if (opts->dist == DIST_CAUCHY || opts->dist == DIST_STUDENT_T) {
				if ((opts->dist == DIST_CAUCHY
						? write_arg_string(stream, &first, "location", opts->location_text != NULL ? opts->location_text : "0")
						: write_arg_string(stream, &first, "df", opts->shape_text != NULL ? opts->shape_text : "5")) ||
					write_arg_string(stream, &first, "scale", opts->scale_text != NULL ? opts->scale_text : "1")) return 1;
			}
			if (!opts->binary_output && (opts->dist == DIST_EXPONENTIAL || opts->dist == DIST_LOG_NORMAL ||
				opts->dist == DIST_BETA || opts->dist == DIST_GAMMA || opts->dist == DIST_WEIBULL ||
				opts->dist == DIST_PARETO || opts->dist == DIST_CAUCHY || opts->dist == DIST_STUDENT_T)) {
				snprintf(number, sizeof(number), "%zu", opts->precision);
				if (write_arg_string(stream, &first, "precision", number)) return 1;
			}
			if (opts->binary_output) {
				if (!first) fputc(',', stream);
				first = false;
				fputs("\"binary\":true", stream);
			}
			const char *encoding = opts->binary_output ?
				(opts->base64_output ? "base64" : (opts->hex_output ? "binary-hex" : "raw")) :
				(opts->hex_output ? "hex" : "text");
			if (write_arg_string(stream, &first, "encoding", encoding)) return 1;
			if (!opts->binary_output && write_arg_string(stream, &first, "delim", opts->delimiter)) return 1;
		}
		fputc('}', stream);
	} else {
		fputs("{\"sv\":3,\"rv\":\"" RANDOMZ_VERSION "\"", stream);
	}
	fputs(",\"notices\":[", stream);
#if RANDOM_CLI_DICE
	if (opts->dice_rolls) {
		fprintf(stream, "\"Dice nominal min-entropy floor: %" PRIu32 " bits (ideal independent fair rolls)\"", opts->dice_bits);
		if (default_range_notice) fputc(',', stream);
	}
#endif
	if (default_range_notice) state_json_write_string(stream, "with the default range 0..99");
	fputs("],\"warnings\":[", stream);
#if RANDOM_CLI_DICE
	if (opts->dice_only) {
		state_json_write_string(stream, "Dice-only seed: no OS entropy used");
		if (debug_warning != NULL) fputc(',', stream);
	}
#endif
	if (debug_warning != NULL) state_json_write_string(stream, debug_warning);
	fputs("]}\n", stream);
	return fflush(stream) == EOF || ferror(stream);
}

static int emit_metadata(const options *opts, const randomz_drbg *drbg,
	int64_t start, int64_t end, uint64_t count, bool has_bounds)
{
	int result = write_metadata(opts, drbg, start, end, count, has_bounds);
	if (result != 0 && opts->state_stdout) return stdout_failure();
	return result;
}

static randomz_distribution public_distribution(distribution dist)
{
	switch (dist) {
	case DIST_NORMAL: return RANDOMZ_DISTRIBUTION_NORMAL;
	case DIST_EXPONENTIAL: return RANDOMZ_DISTRIBUTION_EXPONENTIAL;
	case DIST_POISSON: return RANDOMZ_DISTRIBUTION_POISSON;
	case DIST_GEOMETRIC: return RANDOMZ_DISTRIBUTION_GEOMETRIC;
	case DIST_LOG_NORMAL: return RANDOMZ_DISTRIBUTION_LOG_NORMAL;
	case DIST_BETA: return RANDOMZ_DISTRIBUTION_BETA;
	case DIST_GAMMA: return RANDOMZ_DISTRIBUTION_GAMMA;
	case DIST_WEIBULL: return RANDOMZ_DISTRIBUTION_WEIBULL;
	case DIST_PARETO: return RANDOMZ_DISTRIBUTION_PARETO;
	case DIST_ZIPF: return RANDOMZ_DISTRIBUTION_ZIPF;
	case DIST_BINOMIAL: return RANDOMZ_DISTRIBUTION_BINOMIAL;
	case DIST_CAUCHY: return RANDOMZ_DISTRIBUTION_CAUCHY;
	case DIST_STUDENT_T: return RANDOMZ_DISTRIBUTION_STUDENT_T;
	case DIST_EDGE_BIASED: return RANDOMZ_DISTRIBUTION_EDGE_BIASED;
	case DIST_LOG_UNIFORM: return RANDOMZ_DISTRIBUTION_LOG_UNIFORM;
	case DIST_UNIFORM:
	default: return 0;
	}
}

static int print_distribution_view(int argc, char **argv, const options *opts)
{
	chart_renderer renderer = CHART_UTF8;
	if (!chart_renderer_for_help(argc, argv, &renderer)) return 1;
	randomz_fixed zero = fixed_integer(0);
	randomz_fixed one = fixed_integer(1);
	randomz_fixed two = fixed_integer(2);
	randomz_fixed first = zero;
	randomz_fixed second = zero;
	const char *title = NULL;
	switch (opts->dist) {
	case DIST_NORMAL:
		title = "Normal (Gaussian)";
		first = opts->mean_set ? opts->mean : zero;
		second = opts->stddev_set ? opts->stddev : one;
		break;
	case DIST_EXPONENTIAL:
		title = "Exponential";
		first = opts->rate_set ? opts->rate : one;
		break;
	case DIST_GEOMETRIC:
		title = "Geometric (failures before success)";
		first = opts->probability;
		if (!opts->probability_set) randomz_geometric_probability_parse("0.5", 3, &first);
		break;
	case DIST_POISSON:
		title = "Poisson";
		first = opts->lambda_set ? opts->lambda :
			(opts->mean_set ? opts->mean : one);
		break;
	case DIST_LOG_NORMAL:
		title = "Log-normal";
		first = opts->mean_set ? opts->mean : zero;
		second = opts->stddev_set ? opts->stddev : one;
		break;
	case DIST_BETA:
		title = "Beta";
		first = opts->alpha_set ? opts->alpha : two;
		second = opts->beta_set ? opts->beta : two;
		break;
	case DIST_GAMMA:
		title = "Gamma";
		first = opts->shape_set ? opts->shape : two;
		second = opts->rate_set ? opts->rate : one;
		break;
	case DIST_WEIBULL:
	case DIST_PARETO:
		title = opts->dist == DIST_WEIBULL ? "Weibull" : "Pareto";
		first = opts->shape_set ? opts->shape : two;
		second = opts->scale_set ? opts->scale : one;
		break;
	case DIST_ZIPF:
		title = "Zipf";
		first = opts->shape_set ? opts->shape : one;
		second = fixed_integer(opts->ranks_set ? opts->ranks : 1000);
		break;
	case DIST_EDGE_BIASED:
	case DIST_LOG_UNIFORM:
		title = opts->dist == DIST_EDGE_BIASED ? "Edge-biased integers" : "Log-uniform integers";
		first = fixed_integer(opts->start_set ? opts->start : (opts->dist == DIST_LOG_UNIFORM ? 1 : 0));
		second = fixed_integer(opts->end_set ? opts->end : 99);
		break;
	case DIST_BINOMIAL:
		title = "Binomial";
		first = fixed_integer(opts->trials_set ? opts->trials : 10);
		second = opts->probability_set ? opts->probability : (randomz_fixed){ INT64_C(4611686018427387904), -1 };
		break;
	case DIST_CAUCHY:
		title = "Cauchy";
		first = opts->location_set ? opts->location : zero;
		second = opts->scale_set ? opts->scale : one;
		break;
	case DIST_STUDENT_T:
		title = "Student-t";
		first = opts->shape_set ? opts->shape : fixed_integer(5);
		second = opts->scale_set ? opts->scale : one;
		break;
	case DIST_UNIFORM:
	default:
		print_error("--view requires exactly one alternate distribution");
		return 1;
	}

	printf("Distribution: %s\n", title);
	if (opts->dist == DIST_NORMAL || opts->dist == DIST_LOG_NORMAL) {
		printf("Parameters: mean=%s, stddev=%s.\n",
			opts->mean_text != NULL ? opts->mean_text : "0",
			opts->stddev_text != NULL ? opts->stddev_text : "1");
	} else if (opts->dist == DIST_EXPONENTIAL) {
		printf("Parameters: rate=%s.\n",
			opts->rate_text != NULL ? opts->rate_text : "1");
	} else if (opts->dist == DIST_GEOMETRIC) {
		printf("Parameters: probability=%s.\n", opts->probability_text != NULL ? opts->probability_text : "0.5");
	} else if (opts->dist == DIST_POISSON) {
		const char *lambda_text = opts->lambda_text != NULL ? opts->lambda_text :
			(opts->mean_text != NULL ? opts->mean_text : "1");
		printf("Parameters: lambda=%s.\n", lambda_text);
	} else if (opts->dist == DIST_GAMMA) {
		printf("Parameters: shape=%s, rate=%s.\n", opts->shape_text != NULL ? opts->shape_text : "2",
			opts->rate_text != NULL ? opts->rate_text : "1");
	} else if (opts->dist == DIST_WEIBULL || opts->dist == DIST_PARETO) {
		printf("Parameters: shape=%s, scale=%s.\n", opts->shape_text != NULL ? opts->shape_text : "2",
			opts->scale_text != NULL ? opts->scale_text : "1");
	} else if (fuzz_distribution(opts->dist)) {
		printf("Parameters: range=%" PRId64 "..%" PRId64 ".\n",
			opts->start_set ? opts->start : (opts->dist == DIST_LOG_UNIFORM ? 1 : 0),
			opts->end_set ? opts->end : INT64_C(99));
	} else if (opts->dist == DIST_ZIPF) {
		printf("Parameters: exponent=%s, ranks=%" PRIu32 ".\n",
			opts->shape_text != NULL ? opts->shape_text : "1", opts->ranks_set ? opts->ranks : UINT32_C(1000));
	} else if (opts->dist == DIST_BINOMIAL) {
		printf("Parameters: trials=%" PRIu32 ", probability=%s.\n", opts->trials_set ? opts->trials : UINT32_C(10),
			opts->probability_text != NULL ? opts->probability_text : "0.5");
	} else if (opts->dist == DIST_CAUCHY) {
		printf("Parameters: location=%s, scale=%s.\n", opts->location_text != NULL ? opts->location_text : "0",
			opts->scale_text != NULL ? opts->scale_text : "1");
	} else if (opts->dist == DIST_STUDENT_T) {
		printf("Parameters: degrees=%s, scale=%s.\n", opts->shape_text != NULL ? opts->shape_text : "5",
			opts->scale_text != NULL ? opts->scale_text : "1");
	} else {
		printf("Parameters: alpha=%s, beta=%s.\n",
			opts->alpha_text != NULL ? opts->alpha_text : "2",
			opts->beta_text != NULL ? opts->beta_text : "2");
	}
	putchar('\n');
	distribution_view_output output = renderer == CHART_KITTY ? DISTRIBUTION_VIEW_KITTY :
		(renderer == CHART_SIXEL ? DISTRIBUTION_VIEW_SIXEL : DISTRIBUTION_VIEW_UTF8);
	int status = distribution_view_render(public_distribution(opts->dist),
		first, second, output);
	if (status != RANDOMZ_OK) {
		if (status < 0) print_error("could not render distribution chart");
		else print_errorf("supplied distribution parameters cannot be charted (status %d)", status);
		return 1;
	}
	if (fflush(stdout) == EOF || ferror(stdout)) {
		print_error("stdout write failed");
		return 1;
	}
	return 0;
}

int main(int argc, char **argv)
{
#if defined(_WIN32)
	/* The Microsoft CRT otherwise rewrites LF bytes on stdout and treats
	 * stdin as text, corrupting the cross-platform-identical byte contract. */
	if (_setmode(_fileno(stdout), _O_BINARY) == -1 ||
		_setmode(_fileno(stdin), _O_BINARY) == -1) {
		print_error("could not put standard streams in binary mode");
		return 1;
	}
#endif
#if defined(RANDOMZ_DEBUG_BUILD)
	if (getenv("MUTE_DEBUG_STATUS") == NULL) {
		debug_warning = "randomz: DEBUG build (use -Doptimize=ReleaseFast for shipped output)";
	}
#endif
	program_path = argc > 0 ? argv[0] : RANDOM_CLI_NAME;
	program_name = base_name(program_path);
	options opts;
	if (parse_arguments(argc, argv, &opts) != 0) return 1;
	if (opts.view) return print_distribution_view(argc, argv, &opts);
	if (opts.dist == DIST_ZIPF && !(opts.choose || opts.shuffle || opts.weighted) &&
		randomz_zipf_prepare(opts.shape_set ? opts.shape : fixed_integer(1),
			opts.ranks_set ? opts.ranks : 1000, &opts.zipf_plan) != RANDOMZ_OK) {
		print_error("could not prepare Zipf parameters"); return 1;
	}

	entropy_source entropy = {0};
	randomz_drbg *drbg = &deterministic_state.state;
	rng_source source;
	active_entropy = NULL;

	if (opts.deterministic) {
		if (atexit(cleanup_deterministic_state) != 0) {
			print_error("could not register deterministic state cleanup");
			return 1;
		}
		uint8_t seed[32];
#if RANDOM_CLI_DICE
		if (opts.dice_rolls) {
			if (dice_seed_from_io(&opts, seed) != 0) return 1;
		} else
#endif
		if (opts.seed_set) {
			memcpy(seed, opts.seed, 32);
		} else {
			const char *env_seed = getenv(RANDOM_CLI_SEED_ENV);
			if (env_seed != NULL && *env_seed != '\0') {
				if (!parse_seed(env_seed, seed)) {
					print_errorf(RANDOM_CLI_SEED_ENV " must be an unsigned decimal or "
						"0x-prefixed hexadecimal integer smaller than 2^256, got: %s", env_seed);
					return 1;
				}
			} else {
				if (entropy_open(&entropy, opts.random_source, opts.no_wait) != 0) {
					print_errorf("entropy %s", entropy.error);
					return 1;
				}
				active_entropy = &entropy;
				if (entropy_fill(&entropy, seed, 32) != 0) {
					print_errorf("entropy %s", entropy.error);
					return 1;
				}
			}
		}
		memcpy(opts.seed, seed, 32);
		opts.seed_set = true;
		if (randomz_buffered_drbg_init(&deterministic_state, seed) != RANDOMZ_OK) {
			print_error("could not initialize BLAKE3 DRBG");
			return 1;
		}
#if RANDOM_CLI_DICE
		dice_wipe(seed, sizeof(seed));
#endif
		if (opts.state_set && randomz_buffered_drbg_seek(&deterministic_state, opts.state_position) != RANDOMZ_OK) {
			print_error("state next_pos exceeds the supported position");
			return 1;
		}
		source.fill = drbg_fill_callback;
		source.context = &deterministic_state;
	} else {
		if (entropy_open(&entropy, opts.random_source, opts.no_wait) != 0) {
			print_errorf("entropy %s", entropy.error);
			return 1;
		}
		active_entropy = &entropy;
		source.fill = entropy_rng_fill;
		source.context = &entropy;
	}

	if (opts.choose || opts.shuffle || opts.weighted) {
		int result = handle_stdin_operation(&opts, &source);
		if (result == 0) result = emit_metadata(&opts,
			opts.deterministic ? drbg : NULL, 0, 0, 0, false);
		return result;
	}

	int64_t start;
	int64_t end;
	uint64_t count;
	bool show_defaults = false;
	if (opts.binary_output) {
		start = opts.start_set ? opts.start : (opts.dist == DIST_LOG_UNIFORM ? 1 : 0);
		end = opts.end_set ? opts.end : 255;
		count = opts.count_set ? (uint64_t)opts.count : 0;
		if (start < 0) { print_error("start value must be >= 0 for binary output"); return 1; }
		if (end > 255) { print_error("end value must be <= 255 for binary output"); return 1; }
	} else {
		bool range_scaled = (opts.dist == DIST_UNIFORM || opts.dist == DIST_NORMAL) &&
			!(opts.dist == DIST_NORMAL && (opts.mean_set || opts.stddev_set));
		if (!opts.start_set && !opts.end_set && range_scaled) {
			show_defaults = true;
		}
		start = opts.start_set ? opts.start : (opts.dist == DIST_LOG_UNIFORM ? 1 : 0);
		end = opts.end_set ? opts.end : 99;
		count = opts.count_set ? (uint64_t)opts.count : 1;
	}

	if (range_distribution(opts.dist)) {
		if (start > end) { print_error("start value must be less than or equal to end value"); return 1; }
		uint64_t span = (uint64_t)end - (uint64_t)start;
		if (span >= UINT64_C(9007199254740992)) {
			print_error("an inclusive integer range may contain at most 2^53 values");
			return 1;
		}
	}
	if (opts.dist == DIST_EDGE_BIASED && randomz_edge_prepare(start, end, &opts.edge_plan) != RANDOMZ_OK) {
		print_error("could not prepare edge-biased parameters"); return 1;
	}
	if (show_defaults && !opts.binary_output) {
		default_range_notice = true;
	}

	int result;
	if (opts.dist == DIST_GEOMETRIC) {
		result = emit_geometric(&opts, &source, count);
	} else if (opts.binary_output) {
		bool direct = opts.dist == DIST_UNIFORM && start == 0 && end == 255;
		if (direct) {
			result = emit_binary(&opts, direct_binary_fill, &source, count,
				opts.hex_output, opts.base64_output);
		} else {
			sampled_binary sampled = {&opts, &source, start, end};
			result = emit_binary(&opts, sampled_binary_fill, &sampled, count,
				opts.hex_output, opts.base64_output);
		}
	} else {
		result = emit_text(&opts, &source, start, end, count);
	}
	if (result == 0) result = emit_metadata(&opts,
		opts.deterministic ? drbg : NULL, start, end, count, true);
	if (entropy.file != NULL) fclose(entropy.file);
	state_json_free(opts.state_root);
	free(opts.state_owned_text);
	return result == OUTPUT_CLOSED ? 0 : result;
}
