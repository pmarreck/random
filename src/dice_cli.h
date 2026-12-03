/* Included only by the Zig/C frontend. Transcript I/O and option grammar;
 * Zig owns face validation, entropy accounting, sorting and BLAKE3 framing. */
#ifndef RANDOMZ_DICE_CLI_H
#define RANDOMZ_DICE_CLI_H

static bool decimal_u32(const char *begin, const char *end, size_t digits, uint32_t *value)
{
	if (begin == end || (size_t)(end - begin) > digits) return false;
	uint32_t result = 0;
	for (const char *cursor = begin; cursor < end; ++cursor) {
		if (*cursor < '0' || *cursor > '9') return false;
		uint32_t digit = (uint32_t)(*cursor - '0');
		if (result > (UINT32_MAX - digit) / 10) return false;
		result = result * 10 + digit;
	}
	*value = result;
	return true;
}

static bool dice_shape(const char *text, uint32_t *rolls, uint32_t *sides)
{
	if (!text) return false;
	const char *d = strchr(text, 'd');
	return d && decimal_u32(text, d, 4, rolls) && decimal_u32(d + 1, text + strlen(text), 10, sides) &&
		*rolls >= 1 && *rolls <= RANDOMZ_DICE_MAX_ROLLS && *sides >= 2;
}

static void dice_wipe(void *bytes, size_t length)
{
	volatile unsigned char *cursor = bytes;
	while (length--) *cursor++ = 0;
}

static const char *dice_transcript(const char *path, uint32_t count, uint32_t sides,
	uint8_t *data, size_t limit, size_t *length)
{
	if (path) {
		FILE *in = fopen(path, "rb");
		if (!in) return "could not open dice source";
		*length = fread(data, 1, limit + 1, in);
		const bool failed = ferror(in) != 0;
		fclose(in);
		if (failed) return "could not read dice source";
		return *length > limit ? "dice transcript exceeds the byte limit" : NULL;
	}

#if defined(_WIN32)
	const char *terminal_in = "CONIN$", *terminal_out = "CONOUT$";
#else
	const char *terminal_in = "/dev/tty", *terminal_out = "/dev/tty";
#endif
	FILE *in = fopen(terminal_in, "rb");
	if (!in) return "dice entry requires a controlling terminal or --dice-source";
	FILE *out = fopen(terminal_out, "wb");
	if (!out) { fclose(in); return "could not open controlling terminal for dice prompts"; }
	const int written = fprintf(out,
		"Enter exactly %" PRIu32 " rolls of d%" PRIu32 ", separated by spaces or lines. Finish with a blank line.\n"
		"Before rolling, fix a sequential or color/position order and a cocked/off-table reroll rule. Never selectively reroll.\n"
		"Your terminal may echo faces; use an unlogged terminal.\n", count, sides);
	const int closed = fclose(out);
	if (written < 0 || closed == EOF) { fclose(in); return "could not write dice prompt"; }
	bool blank = true;
	for (*length = 0; *length <= limit; ++*length) {
		int byte = fgetc(in);
		if (byte == EOF) { fclose(in); return "dice entry requires a final blank line"; }
		if (byte == '\n' && blank) { fclose(in); return NULL; }
		data[*length] = (uint8_t)byte;
		if (byte == '\n') blank = true;
		else if (byte != ' ' && byte != '\t' && byte != '\r') blank = false;
	}
	fclose(in);
	return "dice transcript exceeds the byte limit";
}
#endif
