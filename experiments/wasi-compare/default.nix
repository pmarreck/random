# Experimental paired WASI command modules, not shipping packages.
# nix build --no-link --print-out-paths --impure --expr +#   'import ./experiments/wasi-compare { flake = builtins.getFlake (toString ./.); }'
{ flake }:
let
	pkgs = flake.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
	wasiRust = pkgs.pkgsCross.wasi32.buildPackages.rustc;
	vendor = pkgs.rustPlatform.importCargoLock { lockFile = ../../Cargo.lock; };
	src = pkgs.lib.fileset.toSource {
		root = ../..;
		fileset = pkgs.lib.fileset.unions [
			../../Cargo.toml ../../Cargo.lock ../../rust ../../src ../../include ../../lib
			../bend2_expected.lua ../bend2_lua_workload.lua ./zig.c ./rust.rs ./verify
		];
	};
in
pkgs.runCommand "random-wasi-comparison" {
	nativeBuildInputs = [
		pkgs.zig_0_16 pkgs.cargo wasiRust pkgs.rustPlatform.cargoSetupHook
		pkgs.wasmtime pkgs.wasm-tools pkgs.luajit
	];
	cargoDeps = vendor;
} ''
	cp -r ${src} work
	chmod -R u+w work
	cd work
	cargoSetupPostUnpackHook
	cargoSetupPostPatchHook
	export HOME="$TMPDIR" CARGO_HOME="$TMPDIR/cargo" CARGO_NET_OFFLINE=true
	mkdir -p "$CARGO_HOME" "$out/libexec"
	cp .cargo/config.toml "$CARGO_HOME/config.toml"
	substituteInPlace "$CARGO_HOME/config.toml" \
		--replace-fail 'directory = "cargo-vendor-dir"' "directory = \"$PWD/cargo-vendor-dir\""
	export RUSTC=${wasiRust}/bin/rustc
	export CARGO_TARGET_WASM32_WASIP1_RUSTFLAGS="-C linker=${pkgs.lld}/bin/wasm-ld -C linker-flavor=wasm-ld"
	install -Dm644 experiments/wasi-compare/rust.rs rust/randomr/examples/wasi_compare.rs
	cargo build --offline --locked --release --target wasm32-wasip1 \
		-p randomr --no-default-features --example wasi_compare
	install -m644 target/wasm32-wasip1/release/examples/wasi_compare.wasm "$out/libexec/rust.wasm"

	export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-global" ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"
	zig build-lib -target wasm32-wasi -O ReleaseFast \
		--dep fixed --dep fixed_simd -Mroot=src/randomz.zig \
		-target wasm32-wasi -O ReleaseFast -Mfixed=src/fixed.zig \
		-target wasm32-wasi -O ReleaseFast --dep fixed --dep fixed_vector -Mfixed_simd=src/fixed_simd_dispatch.zig \
		-target wasm32-wasi -O ReleaseFast --dep fixed -Mfixed_vector=src/fixed_simd.zig \
		-femit-bin="$TMPDIR/librandomz.a"
	zig cc -target wasm32-wasi -O3 -Wl,--strip-all -Wall -Wextra -Werror \
		-Iinclude experiments/wasi-compare/zig.c "$TMPDIR/librandomz.a" -o "$out/libexec/zig.wasm"

	wasm-tools validate "$out/libexec/zig.wasm"
	wasm-tools validate "$out/libexec/rust.wasm"
	bash experiments/wasi-compare/verify "$out/libexec/zig.wasm" "$out/libexec/rust.wasm"
''
