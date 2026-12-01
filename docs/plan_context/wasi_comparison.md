# Zig and Rust WASI experiment

2026-12-01. These are equivalent Preview 1 **command modules**, not a comparison
between the existing Zig reactor and a Rust CLI. The Zig probe drives the
public buffered C API. The Rust probe drives the public `Drbg` and sampler
APIs. Both use release optimization and stripped ordinary symbols. Both
checksum the same outputs and report the consumed byte cursor. No extra output
files, native SIMD selection, or sampling algorithm changes are involved.

Use the repository's locked nixpkgs tools for reproduction:

```sh
pair=$(nix build --no-link --print-out-paths --impure --expr \
  'import ./experiments/wasi-compare { flake = builtins.getFlake (toString ./.); }')
# Use wasmtime 48.0.0, Node, and LuaJIT on PATH. Optionally pin one CPU with taskset.
node experiments/wasi-compare/bench.mjs "$pair/libexec/zig.wasm" "$pair/libexec/rust.wasm"
```

The Nix derivation validates both modules and runs six cases against the
independent LuaJIT checksum and cursor oracle, plus oversize-input refusals.
The timing script additionally validates every measured workload, not just a
smaller smoke fixture. The checksum is a workload guard, not a proof of
complete stream equivalence or a cryptographic digest.

## Measured run

AMD Ryzen Threadripper 3990X, one CPU, Wasmtime 48.0.0 with compilation caching
and parallel compilation disabled, Zig 0.16.0 and Rust 1.97.1. Startup includes
Wasmtime process launch, uncached compilation/instantiation, and no-draw seed
setup. Throughput is timed inside each guest using a WASI monotonic clock
around the workload after seed setup. Both probes include their optional
timing code in the measured size. The runner alternates language order and
reports medians and sample ranges, not a claimed confidence interval. An early
host-side estimate obtained by subtracting two process runtimes was noisy and
is not used below.

| Metric | Zig | Rust |
| --- | ---: | ---: |
| Stripped command size | 105,150 bytes | 129,583 bytes |
| Startup, 15 runs (median; min–max) | 128.6 ms; 121.0–151.1 | 139.3 ms; 130.7–154.0 |
| DRBG burst and byte checksum | 335.1 MB/s | 429.4 MB/s |
| Standard normal and fixed-value checksum | 10.49 M draws/s | 9.61 M draws/s |
| Exponential, rate 4 | 1.78 M draws/s | 1.27 M draws/s |
| Beta, alpha 1 and beta 3 | 0.870 M draws/s | 0.549 M draws/s |

Nine samples per throughput row. Startup and normal ranges overlapped in
this run; the other three throughput ranges did not. The comparison includes
the two public API shapes and checksum overhead, not just the math kernels.
It does not measure browser engines, entropy imports in the Rust guest, or the
size and startup of a complete Rust reactor.

**Recommendation:** keep the existing Zig reactor as the single shipped WASI
artifact. Rust is worth a second experiment if a concrete bulk-byte consumer
needs it, but these command-probe numbers do not warrant shipping a second
reactor. The existing reactor's independent entropy success/failure and stream
tests still run separately.
