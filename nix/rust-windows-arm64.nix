{ pkgs, source, cargoDeps, toolchain, rustVersion }:
let
	target = "aarch64-pc-windows-gnullvm";
in
pkgs.stdenv.mkDerivation {
	pname = "random-rust-mswin-arm64";
	version = "0.4.0";
	src = source;
	inherit cargoDeps;
	strictDeps = true;
	nativeBuildInputs = [ toolchain pkgs.rustPlatform.cargoSetupHook pkgs.zig_0_16 ];
	dontStrip = true;
	dontPatchELF = true;
	buildPhase = ''
		runHook preBuild
		export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-global"
		export ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"
		mkdir -p "$ZIG_GLOBAL_CACHE_DIR" "$ZIG_LOCAL_CACHE_DIR"
		for linker in tools/zig-rust-linker tools/zig-aarch64-windows-linker; do
		  substituteInPlace "$linker" --replace-fail '#!/usr/bin/env bash' '#!${pkgs.bash}/bin/bash'
		done
		export CARGO_TARGET_AARCH64_PC_WINDOWS_GNULLVM_LINKER="$PWD/tools/zig-aarch64-windows-linker"
		# Rust rlib metadata also distinguishes an official compiler from a
		# source-tarball build of the same commit. Keep compiler and both standard
		# libraries from the same published release, including host build scripts.
		export RUSTC=${toolchain}/bin/rustc
		export RUSTDOC=${toolchain}/bin/rustdoc
		test "$(cargo --version | cut -d' ' -f2)" = "${rustVersion}"
		test "$(rustc --version | cut -d' ' -f2)" = "${rustVersion}"
		test -d "$(rustc --print target-libdir --target "${target}")"
		cargo build --frozen --release -p randomr-cli --target ${target}
		# The native workspace test also compiles these platform-sensitive
		# adapters. Cross-link them here to catch missing OS imports offline.
		cargo build --frozen --release -p randomr --target ${target} \
		  --example bend2_bench --example ziggurat_batch_bench
		runHook postBuild
	'';
	installPhase = ''
		runHook preInstall
		mkdir -p "$out/bin" "$out/share/licenses/random-rust"
		for command in randomr nrandomr drandomr; do
		  install -m755 target/${target}/release/randomr.exe "$out/bin/$command.exe"
		done
		install -m644 LICENSE "$out/share/licenses/random-rust/LICENSE"
		cp -LR ${toolchain}/share/doc/rust "$out/share/licenses/random-rust/rust-toolchain"
		runHook postInstall
	'';
	doInstallCheck = true;
	installCheckPhase = ''
		runHook preInstallCheck
		source build-support/core.sh
		source build-support/fs.sh
		rb_verify_product "$out" rust mswin-arm64 gnu ${target}
		runHook postInstallCheck
	'';
	meta = {
		description = "Standalone Rust Random CLI for Windows ARM64";
		license = pkgs.lib.licenses.mit;
		mainProgram = "randomr.exe";
		platforms = [ "x86_64-linux" ];
	};
}
