{ pkgs }:
let
  source = pkgs.lib.fileset.toSource {
    root = ../.;
    fileset = pkgs.lib.fileset.unions [
      ../build.zig ../build.zig.zon ../include/randomz.h ../src
      ../tests/randomz_abi_test.c ../tools/qualify-zig-unix-native ../LICENSE
    ];
  };
in pkgs.stdenvNoCC.mkDerivation {
  pname = "random-zig-amd64-unix-kit";
  version = "0.4.0";
  src = source;
  nativeBuildInputs = [ pkgs.zig_0_16 ];
  strictDeps = true;
  dontStrip = true;
  dontPatchShebangs = true;
  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-global"
    export ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"
    zig build archive -Dtarget=x86_64-freestanding -Doptimize=ReleaseFast --prefix "$PWD/product"
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p $out/src $out/include $out/lib $out/tests
    install -m644 product/lib/librandomz.a $out/lib/
    install -m644 include/randomz.h $out/include/
    install -m644 src/randomz_cli.c src/build_platform.h src/dice_cli.h src/distribution_view.c \
      src/distribution_view.h src/distribution_charts.inc src/entropy_backend.h \
      src/state_json.c src/state_json.h $out/src/
    install -m644 tests/randomz_abi_test.c $out/tests/
    install -m644 LICENSE $out/
    install -m755 tools/qualify-zig-unix-native $out/qualify
    runHook postInstall
  '';
  meta = {
    description = "Native-link kit for the Random CLI and C ABI on illumos and DragonFly x64";
    license = pkgs.lib.licenses.mit;
  };
}
