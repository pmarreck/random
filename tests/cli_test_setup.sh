# shellcheck shell=bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fixture-cleanup.sh"
# Shared executable selector for every implementation's Bash CLI contract suites.
#
# Set RANDOM_TEST_CLI to an executable path to run that implementation under
# the historical random/nrandom/drandom invocation names. Unset means the
# repository's LuaJIT scripts already present on PATH.

# Compiled Windows --about describes the executable, not the architecture
# of Git Bash (which may run under emulation). Read the PE machine field.
cli_test_windows_arch() {
	local file="$1" magic offset header
	magic=$(od -An -tx1 -N2 -- "$file" | tr -d ' \n')
	offset=$(od -An -tu4 -j60 -N4 -- "$file" | tr -d ' \n')
	if [ "$magic" = 4d5a ] && [[ "$offset" =~ ^[0-9]+$ ]] &&
	   [ "$offset" -ge 64 ] && [ "$offset" -le 16777216 ]; then
		header=$(od -An -tx1 -j "$offset" -N6 -- "$file" | tr -d ' \n')
		case "$header" in
			5045000064aa) printf 'arm64\n'; return 0 ;;
			504500006486) printf 'amd64\n'; return 0 ;;
		esac
	fi
	printf 'Cannot identify Windows architecture of %s\n' "$file" >&2
	return 1
}

cli_test_setup() {
	CLI_TEST_SHIM_DIR=""
	CLI_TEST_TARGET=""
	CLI_TEST_LEAN=0
	local windows=0
	case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) windows=1 ;; esac
	RANDOM_TEST_SEED_ENV="DRANDOM_SEED"
	RANDOM_TEST_OTHER_SEED_ENV="DRANDOMZ_SEED"
	RANDOM_TEST_OTHER_SEED_ENVS="DRANDOMZ_SEED DRANDOMR_SEED DRANDOML_SEED DRANDOMROC_SEED DRANDOMB_SEED"
	if [ -z "${RANDOM_TEST_CLI:-}" ]; then
		return 0
	fi
	case "${RANDOM_TEST_CLI_KIND:-zig}" in
		luajit)
			;;
		zig)
			RANDOM_TEST_SEED_ENV="DRANDOMZ_SEED"
			RANDOM_TEST_OTHER_SEED_ENV="DRANDOM_SEED"
			RANDOM_TEST_OTHER_SEED_ENVS="DRANDOM_SEED DRANDOMR_SEED DRANDOML_SEED DRANDOMROC_SEED DRANDOMB_SEED"
			;;
		rust)
			RANDOM_TEST_SEED_ENV="DRANDOMR_SEED"
			RANDOM_TEST_OTHER_SEED_ENV="DRANDOM_SEED"
			RANDOM_TEST_OTHER_SEED_ENVS="DRANDOM_SEED DRANDOMZ_SEED DRANDOML_SEED DRANDOMROC_SEED DRANDOMB_SEED"
			;;
		lean)
			CLI_TEST_LEAN=1
			RANDOM_TEST_SEED_ENV="DRANDOML_SEED"
			RANDOM_TEST_OTHER_SEED_ENV="DRANDOM_SEED"
			RANDOM_TEST_OTHER_SEED_ENVS="DRANDOM_SEED DRANDOMZ_SEED DRANDOMR_SEED DRANDOMROC_SEED DRANDOMB_SEED"
			;;
		roc)
			RANDOM_TEST_SEED_ENV="DRANDOMROC_SEED"
			RANDOM_TEST_OTHER_SEED_ENV="DRANDOM_SEED"
			RANDOM_TEST_OTHER_SEED_ENVS="DRANDOM_SEED DRANDOMZ_SEED DRANDOMR_SEED DRANDOML_SEED DRANDOMB_SEED"
			;;
		bend)
			RANDOM_TEST_SEED_ENV="DRANDOMB_SEED"
			RANDOM_TEST_OTHER_SEED_ENV="DRANDOM_SEED"
			RANDOM_TEST_OTHER_SEED_ENVS="DRANDOM_SEED DRANDOMZ_SEED DRANDOMR_SEED DRANDOML_SEED DRANDOMROC_SEED"
			;;
		*)
			echo "unknown RANDOM_TEST_CLI_KIND: $RANDOM_TEST_CLI_KIND" >&2
			return 1
			;;
	esac

	local candidate="$RANDOM_TEST_CLI"
	if [ "$windows" -eq 1 ]; then
		candidate=$(cygpath -u -- "$candidate") || return 1
	fi
	case "$candidate" in
		*/*) cli_candidate="$candidate" ;;
		*) cli_candidate="$(command -v "$candidate" 2>/dev/null || true)" ;;
	esac
	if [ -z "$cli_candidate" ] || [ ! -x "$cli_candidate" ]; then
		echo "RANDOM_TEST_CLI is not executable: $RANDOM_TEST_CLI" >&2
		return 1
	fi
	cli_dir="$(cd -P -- "$(dirname -- "$cli_candidate")" && pwd)" || return 1
	CLI_TEST_TARGET="$cli_dir/$(basename -- "$cli_candidate")"
	if [ "${RANDOM_TEST_CLI_KIND:-zig}" = luajit ]; then
		# Lua module lookup is relative to the script's invoked path. Keep its
		# real adjacent aliases instead of relocating it into a shim directory.
		export PATH="$cli_dir:$PATH"
		if [ "$(command -v random)" != "$CLI_TEST_TARGET" ]; then
			echo "RANDOM_TEST_CLI selector did not take control of random" >&2
			return 1
		fi
		return 0
	fi
	CLI_TEST_SHIM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/random-cli-test.XXXXXX")" || return 1
	if [ "$windows" -eq 1 ]; then
		# Stock Git Bash need not be allowed to create symlinks. Keep the
		# .exe extension and real invocation names for the argument parser.
		local name resolved
		for name in random nrandom drandom randomr nrandomr drandomr randoml nrandoml drandoml; do
			cp -- "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/$name.exe" || return 1
		done
		export PATH="$CLI_TEST_SHIM_DIR:$PATH"
		resolved="$(command -v random)"
		if [[ "$resolved" != "$CLI_TEST_SHIM_DIR/random" &&
		      "$resolved" != "$CLI_TEST_SHIM_DIR/random.exe" ]]; then
			echo "RANDOM_TEST_CLI selector did not take control of random" >&2
			return 1
		fi
		return 0
	fi
	if [ "$CLI_TEST_LEAN" -eq 1 ]; then
		printf '#!%s\nRANDOML_INVOKED_AS=randoml exec %q "$@"\n' \
			"$(command -v bash)" "$CLI_TEST_TARGET" >"$CLI_TEST_SHIM_DIR/random"
		printf '#!%s\nRANDOML_INVOKED_AS=nrandoml exec %q "$@"\n' \
			"$(command -v bash)" "$CLI_TEST_TARGET" >"$CLI_TEST_SHIM_DIR/nrandom"
		printf '#!%s\nRANDOML_INVOKED_AS=drandoml exec %q "$@"\n' \
			"$(command -v bash)" "$CLI_TEST_TARGET" >"$CLI_TEST_SHIM_DIR/drandom"
		chmod +x "$CLI_TEST_SHIM_DIR/random" "$CLI_TEST_SHIM_DIR/nrandom" \
			"$CLI_TEST_SHIM_DIR/drandom"
	else
		ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/random" || return 1
		ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/nrandom" || return 1
		ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/drandom" || return 1
	fi
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/randomr" || return 1
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/nrandomr" || return 1
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/drandomr" || return 1
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/randoml" || return 1
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/nrandoml" || return 1
	ln -s "$CLI_TEST_TARGET" "$CLI_TEST_SHIM_DIR/drandoml" || return 1
	export PATH="$CLI_TEST_SHIM_DIR:$PATH"

	# Make a broken selector loud: the suite must actually resolve the chosen
	# executable, otherwise a passing run would say nothing about that target.
	if [ "$CLI_TEST_LEAN" -eq 0 ] &&
	   [ "$(readlink "$(command -v random)")" != "$CLI_TEST_TARGET" ]; then
		echo "RANDOM_TEST_CLI selector did not take control of random" >&2
		return 1
	fi
}

cli_test_cleanup() {
	if [ -n "${CLI_TEST_SHIM_DIR:-}" ]; then
		test_trash "$CLI_TEST_SHIM_DIR"
	fi
}
