# PLAN

Completed work: [log](docs/PLAN_LOG.md). Historical directives and deferred risks: [context](docs/plan_context/legacy_decisions.md).

## Post-shipment distribution enhancements

- [x] Add discrete `--log-uniform` with reciprocal integer masses across all six backends; freeze clipped-range rejection and cursor order, including wide ranges and byte-free singletons (commit 0bb456a; done 2026-12-02 19:38 EST).
- [x] Require LuaJIT-first contracts, frozen byte consumption, library/FFI and shared CLI differentials, `./stats`, and `./bm` for the distribution additions; 56 suites, 3,906 continuation checks, 50,000 draws per shape and 23 matching benchmark digests (commit 0bb456a; done 2026-12-02 19:38 EST).

## Post-shipment physical entropy

- [x] Add interactive `--dice MdN` in LuaJIT, Zig/C and Rust; mix exact roll transcripts with 32 fresh OS bytes, emit a replayable seed, and fail closed on OS entropy refusal (context: docs/specs/2026-08-06-dice-entropy-design.md; commit 0bb456a; done 2026-12-02 19:38 EST).
- [x] Recommend ordered dice entry; sort only on explicit `--dice-unordered` and report the lower conservative multiset min-entropy bound, verified by independent framing and ordering tests (commit 0bb456a; done 2026-12-02 19:38 EST).
- [x] Read dice transcripts from the controlling terminal or explicit `--dice-source`, with exact validation and guidance on predeclared rerolls; the shared pseudo-terminal test preserves stdin for selection (commit 0bb456a; done 2026-12-02 19:38 EST).
- [x] Require at least 256 conservative nominal bits for explicit `--dice-only`; use distinct KDF framing, warn that no OS entropy was used, and independently verify admission and replay (commit 0bb456a; done 2026-12-02 19:38 EST).

## Integration and maintenance

- [x] Qualify pinned Rust 1.100.1 with matching official host/target libraries; retain 1.97.1 MSRV and the Kani pin. Formatting, installed consumers, 56 suites, Windows and macOS ARM64 runtime, Windows benchmark accounting, BSD cross-linking and WASI passed (commits 87bd660 and 0bb456a; GitHub Actions run 47004948649; done 2026-12-02 19:41 EST).
- [x] Publish parameterized bounded-integer, sparse distinct, checked u64 geometric and weighted-index Zig consumer APIs with construction IDs; independent installed consumers check values, cursors and error distinctions (context: docs/plan_context/consumer_sampling.md; commit 0bb456a; done 2026-12-02 19:38 EST).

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
