# shellcheck shell=bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/product_paths.sh"
roc_native_host_supported() {
	case "$(uname -s)/$(uname -m)" in
		Linux/x86_64|Linux/aarch64|Darwin/arm64) return 0 ;;
		*) return 1 ;;
	esac
}
# Shared artifact selector only; every CLI assertion lives in the Bash oracle.
roc_native_setup() {
	case "$(uname -s)" in Darwin) ROC_SHARED_SUFFIX=dylib ;; *) ROC_SHARED_SUFFIX=so ;; esac
	if [ -z "${RANDOM_ROC_NATIVE_DIR:-}" ]; then
		RANDOM_ROC_NATIVE_DIR="$RANDOM_TEST_ROC_OUT"
		bash "$root/roc/build-native" "$RANDOM_ROC_NATIVE_DIR" || return 1
		export RANDOM_ROC_NATIVE_DIR
	fi
	if [ ! -s "$RANDOM_ROC_NATIVE_DIR/lib/librandomroc.a" ] ||
	   [ ! -s "$RANDOM_ROC_NATIVE_DIR/lib/librandomroc.$ROC_SHARED_SUFFIX" ] ||
	   [ ! -x "$RANDOM_ROC_NATIVE_DIR/bin/randomroc" ]; then
		echo "Roc native test RED: selected artifact directory is incomplete: $RANDOM_ROC_NATIVE_DIR" >&2
		return 1
	fi
}
