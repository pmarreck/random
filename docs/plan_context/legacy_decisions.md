# Preserved planning context

Moved from PLAN.md on 2026-09-24 without re-authorizing or resolving these historical items.

## Upstream Roc toolchain, 2026-10-04

This section preserves the October 4 investigation. Later Roc completion and
the five-language release are recorded in
`docs/reports/2026-10-08-ziggurat-production.md`; the unfinished-port statements
below are historical, not current blockers. The later successful affinity
acknowledgment superseded the earlier request for that experiment's result.

The `writing-roc` skill and both syntax/module references have been read. The candidate is official `roc-lang/roc` revision `1a4df199210309bbb6befb1322f7435361bd01e1`, using its `src/flake.nix`. This is not the project's LuaJIT-backend fork. The skill's executable checks used a locally available older compiler, not a built/tested artifact of this exact revision.

The candidate's locked Nix package uses Zig 0.16.0 and nixpkgs `64c08a7ca051951c8eae34e3e3cb1e202fe36786`. Four isolated builds failed when Zig compiled the final `roc` executable with SIGSEGV: ordinary Debug, increased process stack, ReleaseFast with increased stack, and an explicit Linux LLVM-backend packaging patch. Dependencies fetched successfully. These are compiler-build failures, not failures of a randomization port. The LLVM probe disproved the initial guess that switching off the self-hosted x86 backend would suffice.

A fifth isolated probe kept the same official Roc revision and Zig version, but overrode nixpkgs with this project's already-pinned `9fbb54b33e91ee4ca368e35a78e0613c720600b3`; it also failed with SIGSEGV. A sixth forced both LLVM and LLD on Linux and failed at the same final compiler step. No evidence supports declaring one specific backend the cause.

The seventh probe used earlier official upstream revision `64ee0aeddc8cc0db94b446b4e4aee7e7f7c01090` (2026-09-30), the common upstream ancestor of the locally building compiler tree; it failed at the same final executable compilation. A durable coordination note requested a reproducibly working upstream revision or workaround. No fork executable was substituted to conceal these failures.

The eighth probe returned to the original official revision and succeeded with a build-only CPU-affinity cap of 32. The locally building tree's build notes identified Zig 0.16 InternPool thread-index partitioning and Roc's large embedded builtin arrays as the suspected many-core interaction. A graph-level `zig build -j8` does not limit the compiler's own CPU visibility; the affinity cap does. The successful experiment changed no Roc compiler sources. `nix/roc-toolchain.nix` selects at most 32 CPUs from the actual allowed affinity mask, including sparse/nonzero CPU IDs, and applies that mask to the builder and its children. Remove this workaround after the uncapped pinned upstream build passes on a many-core host. The artifact reports `debug-no-git`; its identity is the immutable flake input, not an embedded revision string. Upstream marks Darwin packaging broken; native build evidence remains required before claiming Mac support.

The independent core now contains portable integer Fixed math, the checked single-block BLAKE3 subset needed by this DRBG, exact unsigned-256 seed codecs, caller-owned DRBG state, normal/exponential/Poisson/log-normal/beta samplers, unbiased and normalized integer samplers, and arbitrary-width geometric counts/unsigned BLIP. All business logic is Roc. `Draw` represents a pure request for the next byte chunk and its continuation; deterministic sources are interpreted through explicit state, while an I/O edge can supply each request once. It retains no past byte history or hidden entropy reservoir. It does not disguise an effectful host callback as a pure function.

The optimized native core gate checks 1,084 Fixed oracle cases, 31 frozen official BLAKE3 vectors, 48 DRBG seeks, 1,000 default nonlinear samples, 600 customized nonlinear samples, 720 integer samples and 423 exact geometric BLIP samples, including `2^-1000000`. Custom beta shapes exercise gamma's `alpha<1` branch; means, standard deviations and rates also vary. Sampler comparisons require identical final byte cursors. The Bash gate rejects an empty-success native executable; expectations and native runtime checks are separate. This is finite Linux x86_64 execution evidence, not formal proof or native evidence for other systems. The single-block BLAKE3 module deliberately does not claim general tree hashing.

The next independent module, `Decimal`, implements ASCII decimal and exact-safe-integer parsing, geometric decimal/scientific/`2^N` probabilities, and CLI-facing 0–18-place truncating output. Text and raw-byte APIs share admission rules; malformed UTF-8 and NUL bytes are rejected rather than normalized into numbers. Its tests preceded implementation and compare 969 optimized native parser/formatter/probability cases against LuaJIT, including 2000/2001-digit boundaries, fractional digits beyond 18, the ±2^53 ceiling, large exact integer output, and minimum supported geometric exponents. The installed consumers exercise its probability parser too. The 18-place output limit is specifically the CLI-facing codec contract, not a claim that the internal Fixed mantissa contains only 18 decimal digits.

A subsequent custom-platform fixture exposed a separate upstream ELF writer defect: absolute pointer relocations in `.rodata` prevent its bundled LLD from linking the shared library. A GNU-linker/script diagnostic worked, but Roc's normal linker still rejected the readonly input; relaxing text-relocation protection was rejected. `nix/roc-elf-relro.patch` instead selects writable-at-relocation-time `.data.rel.ro` and the corresponding relocation-section name only when pointer relocations exist. The official upstream dependency remains pinned; this is a narrow packaging patch, not a fork or RNG change. Remove it when the original-source negative control no longer fails and the unchanged native fixture passes upstream. The actual object-writer probe checks x86_64/aarch64 relocation types, payload preservation and non-relocatable readonly sections before/after the patch.

The native custom-platform test now imports the source package and exercises a real generated C ABI through LuaJIT FFI: exact logarithms, derived keys, 197-byte DRBG slices around block/counter/cursor boundaries, 1000 normal samples and final cursors, refusal/empty-read behavior, allocation canaries and zero retained heap blocks after calls. C only transports bytes/numeric outputs and owns memory; all sampled computations remain Roc. Owned output lists return to Roc for its generated drop instead of hand-written refcount manipulation. ELF inspection requires pointer constants inside GNU_RELRO, no TEXTREL and no writable executable segment. These are test-fixture witnesses on Linux x86_64, not production ABI, concurrency, full zeroization or other-platform claims.

The pure `Chart` module now samples all six existing distribution curves into relative U16 heights, exact Fixed axis bounds and a stem-rendering hint. Its tests preceded implementation. The native gate checks 196 shapes/capacities against LuaJIT with exact model fields and 14 refusal controls; installed consumers import and exercise the model too. This does not yet implement the broader semantic spec, raster/dot-grid surfaces or terminal encoders, and does not establish a formal numerical proof.

The new `random-roc-lib` output is a pure **source package** under `lib/roc/random`, not yet a native C ABI library. The full production CLI, chart surfaces/codecs, production C ABI/platform edge, all-direction continuation, statistical checks and end-to-end benchmarks remain unfinished. The default aggregate still contains only the four released implementations. Roc CLI acceptance must reuse the existing Bash bodies and expected results unchanged; language-specific kernel tests are not a substitute. CLI/library outputs must remain separate, with no compiler or CLI runtime in the importable library closure.

## Approved directives (Peter, 2026-08-04)

**Standing permission:** `random`'s public behavior may be changed at will —
Peter is currently its only user. Preserve the existing API surface; replace
internals with superior ones. Behavior changes no longer need per-change
sign-off (this supersedes the "awaits Peter's approval" boundary Einstein
recorded on 2026-08-04).

## Deferred (recorded, deliberately not fixed)
- `LUAJIT_1499_FIXED_IN` in `lib/fixed.lua` (currently `1785606157`) is a magic constant with no AUTOMATED link to `flake.nix`'s pinned LuaJIT toolchain -- MANUALLY verified aligned as of 2026-08-02 (`flake.nix`'s `luajitFixed` override pins exactly the commit whose roll number is this constant; see `docs/luajit-1499-pin-investigation.md`), but nothing enforces that alignment going forward. A manual bump of either side (the constant, or the nixpkgs LuaJIT pin once the override above is dropped) could drift silently — e.g. pinning a LuaJIT built after the real #1499 fix but forgetting to lower the constant just wastes the ~5.7x mitigation cost forever; getting it backwards (raising the constant past a build that still has the bug) would silently reintroduce the miscompilation. No test currently cross-checks the constant against the toolchain's actual `jit.version`; would need something like a check step that builds against `pkgs.luajit` and asserts `jit.version`'s roll number against the constant in both directions.
- `./test`'s exit code is the raw suite-failure count, unclamped — wraps modulo 256 past 255 failing suites. With 9 suites today and a required-suite manifest that fails loudly if any goes missing or non-executable, this is unreachable in practice; not worth guarding until the suite count grows by two orders of magnitude.
- `./test`'s `for suite in ... ; do [ -x "$suite" ] || continue; ...` glob loop would treat an executable directory as a suite (and then fail confusingly when `timeout` execs it). No directory named `*_test` (or `kernel_bc_sweep`/`kernel_jit_diff`) exists under `tests/` today; low risk, not fixed.
- `tests/random_test`'s power-of-two range classifier (Test 20d) sweeps 2^33..2^52, not the full 2^33..2^62 the original finding specified. `M.parse_int_safe`'s later 2^53 CLI ceiling (finding #3 in `docs/codex-fix-report.md`) makes spans above 2^53 unreachable through CLI range components at all -- not a weakening of the range-rejection fix now carried by `drbg_range`, which uses unconditional u64 arithmetic with no reference to that ceiling. Recovering full coverage to 2^62 would need a Lua-level test entry point into `drbg_range` (currently a local, unexported function in `bin/random`); not worth the refactor for a range no CLI invocation can produce.

## Open-item audit, 2026-10-04

Five completed items were retired verbatim to `docs/PLAN_LOG.md`. The remaining
items are still open: existing source selectors, abstract proofs, and shared
oracles do not establish the deferred native execution or stronger proofs.
Geometric is now a current requirement; binomial remains a later enhancement.
The approved geometric convention counts failures before success, starting at
zero. The new language implementation targets upstream Roc, not a LuaJIT-codegen
fork, and must expose an independently consumable library as well as its CLI.

### Numeric corrections and remaining scope

The tiny-negative cosine defect was corrected across all five scalar cores and
the SIMD kernels in `d0a473e` on 2026-10-14. A negative fractional turn can round
its positive wrap to exactly one turn. Reduction then produces index four with
zero residual angle; it must select cosine(0), which is one. The old sine(0)
dispatch returned zero. Frozen endpoint controls failed before implementation in
each language, and the new production-linked Lean theorem also failed because
the proposition was false.

`cosine_wrapped_endpoint` now proves the actual Lean result for every nonzero
negative-fraction input whose actual wrap equals one; a second theorem proves
the concrete negative 2^-100 witness. These are endpoint refinement results,
not real-valued trigonometric error bounds or distribution-law certificates.
The 43-suite default runner, LuaJIT interpreter controls and extended Zig/Rust
SIMD exact-output checks passed. Roc additionally checks 24 fixed endpoint
values in optimized native code. The five-language frozen sampler and
continuation fixtures were unchanged and passed.

The legacy scalar normalized-integer endpoint admission gap and rejected-tail
saturation were corrected across all five implementations in release 0.4.0.
The production report records the failing independent endpoint controls and
subsequent scalar/batch validation; this is no longer an outstanding task.

### Platform and proof limits

Solaris/illumos selects `getrandom`; DragonFly selects `arc4random_buf`.
Preprocessing controls pin these source choices, but Zig 0.16 lacks a usable
cross-sysroot for the existing full builds. Native or cross runtime evidence is
still required. Lean's C entropy edge is cross-compiled/provenance-gated for
Linux, macOS, BSD, and Windows; this does not establish native Lean runtime support
on those systems.

Lean chunking tests compare actual bytes around 63/64-byte and
65,535–65,538-byte boundaries. Its abstract chunking theorem has not yet been
connected formally to the byte content of `Blake3.xofAt` and `Drbg.fill`.

### Chart boundary contract

The intended shared pipeline is semantic `Chart.Spec` → normalized canonical
`Chart.Model` → indexed raster/dot-grid surfaces → independent Kitty/Sixel/Braille
codecs. Terminal detection and writes remain at the I/O edge. Fixtures should
identify which boundary disagrees, including compiled-native ESC framing tests.

### Password-generator entropy assessment

For one uniform zero-based index into a nonempty dictionary, use the canonical
Zig-backed command. Make the count explicit in scripts and abort on error:

```bash
index=$(random --true-random --count 1 "0...${dictionary_size}") || exit 1
```

`...` excludes the upper bound. Validate dictionary size before invoking the
command; the maximum supported range cardinality is 2^53. Keep output out of
shell tracing and logs. Do not furnish a seed, continuation, or custom random
source. `--true-random` overrides seed environment variables and samples from
the OS source; auto-seeded deterministic mode is not equivalent because it
prints the replay seed to stderr.

In [the Zig range implementation](../../src/randomz.zig#L151), spans up to 2^32
consume a 32-bit word; larger spans consume a 64-bit word. Each path rejects
the incomplete final residue block before reducing modulo the span, so each
index has exactly the same multiplicity given a uniform source. A singleton
needs no entropy. [The C frontend](../../src/randomz_cli.c) uses that public
ABI, not a separate integer generator.

[Backend selection](../../src/entropy_backend.h) uses `getrandom` on Linux and
the Solaris/illumos source selectors, `arc4random_buf` on macOS and selected
BSDs, and `BCryptGenRandom` with the system-preferred flag on Windows. The
generic Unix branch uses `getentropy`. This describes dispatch, not execution
on all those platforms. On Linux the default `getrandom` waits for readiness,
retries `EINTR`, and fills the remainder after a positive short read. It falls
back to `/dev/urandom` only on `ENOSYS`; `--no-wait` instead errors if the
pool is unavailable or uninitialized. The explicit-file/read fallback fills
the request or fails on EOF/read error; it never substitutes clock data or
zeros. See [Linux getrandom(2)](https://man7.org/linux/man-pages/man2/getrandom.2.html)
and [Microsoft's CNG guidance](https://learn.microsoft.com/windows/win32/secbp).

Each new CLI process asks its OS provider; it does not inherit a Random
user-space DRBG in the recommended mode. An embedded caller must not reuse a
copied or fork-inherited seeded context, buffer, or buffered `FILE` entropy
stream; obtain fresh OS randomness in the child. OpenBSD specifically documents
[fork reseeding for arc4random](https://man.openbsd.org/arc4random.3); do not
infer that every caller-owned or foreign libc provider has the same guarantee.

With a trusted, initialized kernel source and the same range, GNU
`shuf --random-source=/dev/random -i "0-$((dictionary_size-1))" -n 1` is
also a sound choice. The difference here is direct OS API use where available,
portable backend selection, and an explicit exclusive endpoint, not a claim
that the same distribution has stronger entropy. The Linux
[`random(4)` manual](https://man7.org/linux/man-pages/man4/random.4.html)
documents the legacy device semantics and early-boot distinction. The
[GNU Coreutils manual](https://www.gnu.org/software/coreutils/manual/coreutils.html)
documents the inclusive `shuf` range and external-source exhaustion behavior.

Evidence: `3edfc5e` passed the full 51-suite Linux gate, which includes backend
selection, C ABI, shared CLI bounds, and deterministic entropy-error controls.
A direct Linux Zig/C probe also verified one OS-backed index in `0...3`,
rejected a scripted `0xffffffff` before accepting `0x00000002`, and failed
with no index when a two-byte pipe could not fill the four-byte draw. Those
fixtures test logic and failure handling, not the quality of the kernel CSPRNG.
No password tool or dotfile was changed.
