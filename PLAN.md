# PLAN

Completed work: [log](docs/PLAN_LOG.md). Historical directives and deferred risks: [context](docs/plan_context/legacy_decisions.md).

## Distribution charts


## Canonical cross-platform build architecture


## Event-addressed RNG investigation

- [ ] Qualify the owner-approved library-only keyed-BLAKE3 event-addressed RNG with independent vectors, event-isolation controls, and benchmarks; keep noncryptographic sources as benchmark comparators only (context: docs/plan_context/bend2_evaluation.md#proposed-v1).

## Platform coverage

- [x] Execute native Zig Windows ARM64 copy publication, adjacent DLL placement, seeded and OS entropy draws, and all 96 installed self-tests on a case-insensitive filesystem (commit 0f5890a; GitHub Actions run 46984950612; done 2026-12-02 17:31 EST).
- [x] Qualify separate official Roc CLI, FFI and source packages on macOS ARM64; 106 shared self-tests, 223 CLI differentials and independent static/shared C ABI and source consumers passed (this change; done 2026-12-02 18:11 EST). Linux ARM64 passed at 78dde45 (run 46978398521).
- [x] Link and execute the Nix amd64 kit natively on OmniOS r151060 and DragonFly 6.4.2 under QEMU/KVM; C ABI, frozen stream, fresh OS entropy, and explicit EOF checks passed (this change; done 2026-12-02 17:57 EST). Oracle Solaris itself was not tested.

## Post-shipment distribution enhancements

- [x] Expose `--gamma` across all six backends, reusing the Marsaglia-Tsang sampler with no beta stream change; cover exact cursor parity, charts, analytic CDF checks and benchmarks (this change; done 2026-12-01 19:02 EST).
- [x] Add `--weibull` for lifetime and latency models across six backends, with a four-byte draw, shape/scale charts and analytic CDF checks (this change; done 2026-12-02 15:43 EST).
- [x] Add `--pareto` and discrete `--zipf` across all six backends; 52 suites, 3,048 continuation checks, 50,000 samples per parameter set, and benchmark digest parity passed (commit 0f5890a; done 2026-12-02 17:25 EST).
- [x] Add discrete `--binomial` with exact endpoint behavior across all six backends; full 53-suite gate, independent CDF checks and benchmark digests passed (commit a65b505; done 2026-12-02 17:54 EST).
- [x] Add `--cauchy` and `--student-t` across all six backends; full 53-suite gate, 3,516 continuation checks, independent CDF checks and benchmark digests passed (commit a65b505; done 2026-12-02 17:54 EST).
- [ ] Add fuzzing-oriented `--edge-biased` integers concentrated on zero, ±1, both bounds, powers of two, and powers-of-two ±1.
- [ ] Add fuzzing-oriented `--log-uniform` sizes spanning orders of magnitude.
- [ ] Require LuaJIT-first contracts, frozen byte consumption, library/FFI and shared CLI differentials, `./stats`, and `./bm` coverage for each new distribution in every implementation.

## Post-shipment physical entropy

- [ ] Add interactive `--dice MdN` entropy supplementation using the contract in `docs/specs/2026-08-06-dice-entropy-design.md`. Default mode combines 32 OS-CSPRNG bytes and the canonically framed roll sequence through a domain-separated BLAKE3 derivation, prints the resulting replay seed, and fails if the OS source fails rather than silently downgrading.
- [ ] Support ordered sequential entry (or a color/position order chosen before rolling) as the recommended mode. Offer explicit unordered entry only by sorting and reporting its lower conservative min-entropy; never credit it with the ordered `M*log2(N)` estimate.
- [ ] Keep secret roll transcripts out of argv, shell history, and process listings: prompt through the controlling terminal, with an explicit file source for automation/tests. Require exact count/range validation, predeclared cocked/off-table reroll rules, and no selective rerolls.
- [ ] Make dice-only operation a conspicuous explicit mode, require at least 256 bits of conservative nominal min-entropy, and distinguish its framed input from OS-plus-dice mode. Hashing and the DRBG KDF must never be described as creating entropy.

## Integration and maintenance

- [ ] Qualify a coordinated Rust 1.100.x Nix toolchain update when scheduled; prefer 1.100.1 over 1.100.0, match the official Windows ARM64 compiler and both standard libraries, preserve MSRV and Kani pin, and run format/lint, full tests, external consumers and target checks.
- [ ] Specify and add parameterized bounded-integer, sparse distinct, checked u64 geometric and weighted-index consumer APIs with Zig-native entrypoints and construction IDs (context: docs/plan_context/consumer_sampling.md).
- [x] Close the output pacing investigation without a flag by owner decision; pipe backpressure controls delivery and slowing reads adds no entropy or statistical quality (done 2026-12-02 17:37 EST).

## Formal verification

### Distribution proofs and Lean

- [ ] Prove production-linked distribution laws and explicit parameter-dependent deviation/failure bounds for uniform, normal, normalized integers, exponential, Poisson, log-normal, beta, Gamma and geometric; preserve shared CLI acceptance and distinguish ideal-source assumptions from cross-language refinement (context: docs/plan_context/distribution_proofs.md).
- [ ] Complete MAX-mantissa/general-multiplication Kani proofs and minimize non-reproducing SMT diagnostics (context: docs/reports/2026-09-30-kani-contracts.md).
- [ ] Connect actual Lean `Blake3.xofAt`/`Drbg.fill` byte content to the abstract chunking theorem, beyond existing boundary differentials.
- [ ] Unify remaining Lean deterministic/entropy samplers through a pure byte-source effect and separate interpreters; geometric already uses this boundary.
- [ ] Add native Lean aarch64 Linux/macOS runtime/digest legs and determine a supported Windows Lean toolchain.
- [ ] Port Lean's canonical chart pipeline to other cores, keeping terminal detection/writes at the edge and codecs separately testable (context: docs/plan_context/legacy_decisions.md).
- [ ] Pin cross-language chart spec/model/surface/codec fixtures, including native Kitty/Sixel ESC framing controls.

### Experimental Bend 2 backend

- [ ] Measure caller-owned Bend deterministic read-ahead, prepared ranges/batches and exact wide-division/remainder improvements individually before considering promotion (context: docs/plan_context/bend2_evaluation.md).
- [x] Investigate the intermittent nonpositive-clock rejection. Answer: the startup probe ran an unrelated tiny throughput sample after READY; stop after verified readiness and aggregate the separate checked throughput smoke batches without accepting invalid clocks or changing baselines (this change; done 2026-12-01 14:35 EST; context: docs/plan_context/bend2_evaluation.md#measurement-contract).
- [ ] Strengthen executable-linked Bend stream/arithmetic/sampler refinement beyond the four initial invariants and address documented runtime/erasure/stress gaps (context: docs/reports/2026-10-20-bend2-full-evaluation.md).
- [ ] Execute native Bend C-ABI/CLI checks on aarch64 Linux/macOS before widening the Linux-x86_64-only runtime evidence.
