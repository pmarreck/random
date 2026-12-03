{ pkgs }:
let
  version = "2026-11-30-67e986d";
  release = "https://github.com/roc-lang/nightlies/releases/download/nightly-${version}";
  compiler = pkgs.fetchurl {
    url = "${release}/roc_nightly-macos_apple_silicon-${version}.tar.gz";
    sha256 = "6f9501097a70f11ff89408e3d4e1e0fa804899979f528d532469873bd41d3bce";
  };
  # This source and the compiler asset have the same upstream
  # revision. C glue and notices must agree with the actual runtime layouts.
  sourceArchive = pkgs.fetchurl {
    url = "${release}/roc_nightly-source-${version}.tar.gz";
    sha256 = "c2cd39a5ff532099fb993f14df2c1d12e7387007fc51e971c86e2c6b8831dcb9";
  };
  source = pkgs.runCommand "roc-source-${version}" { } ''
    mkdir "$out"
    tar -xzf ${sourceArchive} -C "$out" --strip-components=1
    test -s "$out/LICENSE" && test -s "$out/src/glue/src/CGlue.roc"
  '';
in pkgs.stdenvNoCC.mkDerivation {
  pname = "roc-nightly";
  inherit version;
  src = compiler;
  passthru = { sourceTree = source; };
  dontBuild = true;
  dontStrip = true;
  installPhase = ''
    mkdir -p "$out/bin" "$out/libexec/roc"
    cp -R roc darwin legal_details LICENSE "$out/libexec/roc/"
    ln -s ../libexec/roc/roc "$out/bin/roc"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    "$out/bin/roc" --version | grep -F 67e986d
  '';
  meta = {
    platforms = [ "aarch64-darwin" ];
    license = pkgs.lib.licenses.upl;
  };
}
