# Consumer sampling requests

An October 4 consumer request needs deterministic shaped positions over ranges
as large as about 2^40, plus sparse distinct sampling and weighted choice.
These remain follow-up APIs. The Roc port and the coordinated Ziggurat migration
are now shipped in release 0.4.0. Existing replay contracts still need explicit
construction identifiers when a new API changes integer conversion or rejection.

The proposed surfaces need contracts before implementation:

- Parameterized bounded integers: normal mean/stddev, anchored exponential,
  range-mapped beta and log-normal. Define integer conversion, conditioning on
  the inclusive bounds, rejection/work limits, exact byte consumption and
  insufficient-support errors. The consumer's original million-step Box–Muller
  concern was superseded by the 0.4.0 Ziggurat construction's 55-bit coordinates.
  Existing normalized integers still fix the center and width/6 scale; they do
  not supply the requested independently parameterized bounded sampler.
- Uniform k-distinct values in [0,n): O(k) storage via sparse Fisher-Yates or
  Floyd, with explicit k>n refusal. Shaped distinct sampling additionally needs
  duplicate handling and narrow-support/work-limit policy.
- A u64 geometric convenience conversion must fail on overflow, never clamp or
  wrap. Canonical Fixed uses a separate binary exponent, so probabilities near
  1e-12 are representable; it is not limited to a fixed absolute quantum.
- Weighted index and direct Zig Source/Drbg entrypoints should share the same
  pure selection logic as any C ABI. Roc now supplies a weighted-index API;
  that alone does not establish the requested Zig-native consumer surface.
- Each new construction needs an identifier and independent frozen vectors
  covering seed, parameters, output and next byte cursor. Record the existing
  implementation revision separately from the construction identifier.

Keep LuaJIT-first contracts and all-language comparisons. Do not claim full
u64 endpoints when the specified API admits only the exact-position domain.

## Reconciliation, 2026-10-14

The October 4 request is preserved here and in PLAN. The first contract milestone
should specify the existing exact-position domain (including about 2^40-sized
ranges), integer rounding, bounded work, failure effects and construction IDs.
Full u64 shaped endpoints and shaped distinct sampling remain separate extensions;
neither may be inferred from a checked u64 geometric conversion. The consumer
must retain its implementation revision alongside each construction identifier.

## Zig-native contracts (2026-12-02)

Use `Drbg.init(&seed)`, `rng.source()`, `rng.seek(byte_position)` and `rng.zeroize()`
directly from the installed Zig module. A caller can instead construct a
`Source` wrapping its own C-compatible fill callback. These new APIs do not
change the seeded CLI's existing normalized sampler.

- `BoundedInteger.init(lo, hi, shape).sample(source)` (`bounded-integer/fixed-reject-v1`)
  accepts inclusive endpoints in ±2^53. It rounds half away from zero and
  rejects raw candidates outside the cells belonging to `[lo, hi]`; it never
  clamps. It uses parameterized normal, anchored exponential, mapped beta
  (`lo + (hi-lo)*beta`), and unshifted log-normal candidates. Prepared shape
  admission validates finite canonical fixed parameters, requires positive
  scale/rate/beta shapes in `[2^-20,2^21)`, and rejects statically impossible
  exponential or log-normal sides. A validated singleton consumes no bytes.
  A call returns `SamplingExhausted` after 1024 rejected candidates or before
  reading more than 65,536 bytes, including inner rejection paths. Any bytes
  already returned by the source stay consumed.
- `distinct(source, allocator, n, results)` (`distinct/sparse-fisher-yates-v1`)
  returns `results.len` draws without replacement from `[0,n)`, in draw order.
  It uses O(k) caller-allocated space, refuses `k>n` or `n>2^53`, and validates
  or allocates before the first read. Discard the output on source failure.
- `geometricU64(source, prepared, scratch)` (`geometric/block-candidate-u64-v1`)
  follows the existing arbitrary-width sampler, then checks the result width.
  An actual result longer than eight magnitude bytes returns `ResultOverflow`;
  insufficient caller scratch is `BufferTooSmall`. Neither error clamps or
  wraps a count. Keep using unsigned BLIP when results may exceed u64.
- `weightedIndex(source, weights)` (`weighted-index/integer-prefix-v1`) returns
  a zero-based index for nonnegative integer weights of total 1..2^53. It
  shares the installed Zig C ABI implementation and has the same draw order
  as the weighted CLI. Invalid weights and a total of one consume no bytes.

The separate installed-module Zig consumer pins LuaJIT values and cursors for
all four prepared shapes, sparse sampling over 2^40 positions, and weighted
selection. Directed controls distinguish exhausted rejection, a wide result,
and insufficient scratch from an ordinary non-failure. This is an API/replay
contract, not a distribution proof for the fixed-point composite samplers.
