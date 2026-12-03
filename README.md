# random

[![Mechatron Prime CI](https://img.shields.io/endpoint?url=https%3A%2F%2Fthelio-nixos.tail66c90.ts.net%2Fbadges%2Frandom.json&style=for-the-badge)](https://thelio-nixos.tail66c90.ts.net/mechatron-prime/)

`random` is a cryptographically secure command-line generator built around an
unusual guarantee: given the same seed and arguments, it emits bit-identical
output across supported operating systems and CPU architectures—including for
normal, exponential, Poisson, geometric, log-normal, and beta distributions. True-random
mode instead draws fresh entropy from the operating system CSPRNG and is
intentionally not reproducible.

The project provides five independent matching implementations: the original
[LuaJIT](https://luajit.org/) oracle, a Zig core exposed through a public C ABI
and dogfooded by a C CLI, a pure-core Rust library with a separate Rust CLI,
a Lean 4 implementation with a byte-preserving native launcher, and an upstream
Roc pure core with a C I/O frontend (Linux and macOS ARM64). `randoml` owns
its BLAKE3 DRBG, integer-only numeric kernel, distributions, state parser,
formatting, stdin operations, and canonical chart model; it does not launch or
link another implementation. Lean's kernel additionally checks selected
production invariants.
A seeded BLAKE3 keyed XOF powers cross-platform-identical deterministic streams;
stdin operations and multiple output encodings make the same small tool useful
beyond number generation.

The default `random`/`nrandom`/`drandom` commands select the canonical
implementation, currently the C frontend over Zig. The original LuaJIT command
family remains available from `luajit/` or the explicit `random-luajit` Nix
package. Backend-specific `randomz`/`nrandomz`/`drandomz` use Zig, and
`randomr`/`nrandomr`/`drandomr` use Rust. `randoml`/`nrandoml`/`drandoml` use
the independent Lean implementation described above; Linux additionally supplies
`randomroc`/`nrandomroc`/`drandomroc`. The invocation name selects normalized or
deterministic mode in every family.

## Features

- **Distributions:** uniform (default), normal (fixed-point Ziggurat), exponential, Poisson, geometric (failures before success), log-normal, beta
- **Sparse-event gaps:** geometric counts have no u32/u64 ceiling; exact decimal/hex output and unsigned BLIP support probabilities such as `1e-20` and `2^-100` ([contract](docs/specs/2026-10-04-geometric-distribution.md))
- **Cryptographically secure sources:** the platform OS CSPRNG, or a deterministic BLAKE3 keyed XOF (`-d`/`--seed`)
- **Stdin ops:** `--choose` one item, `--shuffle` all items, `--weighted` (`value:weight`)
- **Output formats:** decimal, `--hex`, `--base64`, raw `--binaryoutput`
- **Continuous output:** binary output keeps streaming unless a count is
  supplied; `--stream` does the same for numbers and every distribution,
  with bounded buffers and normal pipe backpressure
- **Visual distribution help:** append `--help` to an alternate-distribution
  flag for its shape; Kitty and Ghostty receive an embedded PNG via Kitty
  graphics, WezTerm receives Sixel, and other terminals (including every
  automatic invocation inside tmux) receive Braille; use `--view` to render
  the shape from parameters supplied on that invocation
- **Portable continuation:** deterministic invocations emit resumable JSON
  state on stderr; any implementation can continue state from either of the
  others, without writing state to disk. `--state-stdout` instead appends the
  same state as the final stdout line for simple `tail -n1` shell pipelines
- **Reproducible across platforms:** seeded streams are bit-identical across machines, operating systems and CPU architectures — verified on x86_64-glibc, x86_64-musl, aarch64-Linux and native aarch64-macOS — because all math runs on an integer-only kernel instead of the platform's libm — see [Determinism](#determinism) below
- **Embeddable core:** `librandomz.a` plus `randomz.h`; callers own DRBG state
  and provide entropy through a callback, so the Zig core performs no I/O
- **Native Rust library:** the `randomr` crate exposes the caller-owned DRBG,
  integer-only fixed arithmetic, samplers, and curve generation; only its
  explicitly selected `entropy` module performs I/O
- **Lean 4 implementation and proofs:** `lean/Randoml` independently implements
  the complete CLI/core surface and proves cursor advancement, key preservation,
  seek/range bounds, canonical-value boundary properties, curve saturation, and
  production shuffle-population invariants under Lean's kernel; see the exact
  proved/tested/assumed boundary in the
  [Lean evaluation report](docs/reports/2026-08-26-lean4-evaluation.md).
  The separate [distribution proof layer](docs/reports/2026-10-07-distribution-proof-certificates.md)
  additionally certifies core fractional-uniform CDF error at most 2^-32 and the
  direct geometric core domain p in [1/2,1), with explicit finite-cap error/failure
  at most (1-p)^R; other distribution proof obligations remain open
- **WASM build:** `randomz-wasi.wasm` exports the same deterministic core plus
  a fail-closed adapter to the host's WASI `random_get`; the pure Rust core is
  compile-gated for `wasm32-wasip1`, while an equivalent Rust artifact is
  deferred until a measured size/performance comparison decides whether
  shipping one or both is useful
- **Small runtime surface:** LuaJIT for the oracle CLI; libc for `randomz`;
  `randomr` is a native Rust executable; `randoml` uses the Lean runtime plus a
  thin C boundary for raw argv, OS entropy, and terminal-transport Base64

### Determinism

Seeded streams are **bit-identical across runs, machines, operating systems and
CPU architectures**. All math runs on an integer-only software float
(`lib/fixed.lua`) rather than the platform's libm, because libm transcendentals
are not portable: IEEE-754 pins down `+ - * / sqrt` and says nothing about
`log`, `cos` or `exp`. Measured glibc vs musl over this program's actual input
domain, `log` differs on 0.006% of inputs, `cos` on 3.06%, and `exp` on 8.85% —
which meant roughly 3% of seeded "normal" values differed between two builds of
the same source at the same seed.

The deterministic generator accepts only an unsigned decimal integer or a
`0x`-prefixed hexadecimal integer smaller than 2^256. Both spellings are
serialized as the same 32-byte big-endian value, passed through BLAKE3's
derive-key mode with context `random drbg 2026-08-04 v1`, then used as the key
for a BLAKE3 XOF over the empty message. Multibyte draws are assembled
big-endian. Default binary output over `[0,255]` is the contiguous XOF byte
stream; other integer ranges use rejection sampling.

The KDF provides domain separation, not extra entropy. A small or public seed
is reproducible and therefore predictable. If deterministic mode is requested
without a seed, the program obtains 32 bytes from the OS and includes the full
`0x`-prefixed seed in its JSON stderr state. Compromise of
that seed/key reveals the stream; this interface does not claim backtracking
resistance or state-compromise recovery.

If unpredictability matters, treat the seed as sensitive: command-line
arguments, shell history, environment variables, and captured stderr may expose
it. The CLI's replay feature is not a secret-storage mechanism.

That portability claim is measured, not argued. On an x86_64-Linux Nix host,
`./crossarch` (`tests/cross_arch_diff`) runs three local/emulated legs built
from pinned sources — x86_64-glibc, x86_64-musl, and aarch64-Linux — and
requires byte-identical output from all of them. Set
`CROSS_ARCH_REMOTE=peters-macbook-pro-m4-max` to add the recorded native
aarch64-macOS Apple-silicon leg (requires `ssh` and `rsync`). It also runs two deliberately
fragile controls that *must* diverge (platform libm across libcs, out-of-range
`double`→int conversion across architectures), because an "identical" verdict
from a comparison that could not have detected a difference proves nothing.
Results and caveats: [`docs/cross-architecture-evidence.md`](docs/cross-architecture-evidence.md).
The same local run compares 63 end-to-end invocations from native x86_64 and
emulated aarch64 Rust executables to the LuaJIT oracle.

While building this kernel we found and filed
[LuaJIT/LuaJIT#1499](https://github.com/LuaJIT/LuaJIT/issues/1499), an
unsigned negate-then-branch trace-compiler miscompilation that silently
corrupted this exact kernel shape. It is fixed upstream, but `lib/fixed.lua`
still ships a `jit.off` mitigation, gated at load time on the running
`jit.version` against the commit that carries the fix — most systems will be
on a pre-fix LuaJIT build for a long time yet. That mitigation is not free:
measured ~5.7x slower on the soft-float distributions (`--normalized`,
`--exponential`, `--poisson`, `--log-normal`, `--beta`, `--gamma`, `--weibull`,
`--pareto`, `--zipf`) while it's active, and
nothing on the integer-only paths. Once your LuaJIT is built from the fix
commit or later, the mitigation switches itself off automatically.

#### Compatibility note

The BLAKE3 migration deliberately breaks all legacy seeded streams and
removes legacy state-file compatibility. Earlier integer-kernel conversion also
changed seeded alternate-distribution output. Fractional range bounds are not
accepted — `random 1.5..6.5` is an error, not a silently-truncated range.

#### `$IFS` is not part of the reproducibility contract

The default output delimiter (and default stdin item delimiter for
`--choose`/`--shuffle`/`--weighted`) is always a newline, regardless of
the shell's `$IFS`. Earlier versions derived the default from `$IFS`,
which meant a seeded stream's exact bytes — and even which stdin item a
`--choose`/`--shuffle`/`--weighted` call selected — silently depended on
an ambient shell variable neither the seed nor the command line
mentioned. Same seed, same arguments, different `$IFS`, different
output. `--delimiter` remains the explicit, documented control for
anyone who wants something other than newline.

## Usage

```sh
random                              # uniform 0-99
random 1..6                         # inclusive uniform range
random 1...7                        # same values; three dots exclude 7
random -n --mean 50 --stddev 10     # normal distribution
random --exponential --rate 4       # exponential with rate 4
random --poisson --lambda 5         # --mean 5 remains an exact alias
drandomz --seed 42 --geometric --probability 1e-20 -c 2 # exact wide gaps
random --beta=3 --alpha=1 --view    # chart Beta(alpha=1, beta=3)
random --gamma=0.5 --rate=2.5 --view # chart Gamma(shape=0.5, rate=2.5)
random --weibull=1.5 --scale=3 --view # chart Weibull(shape=1.5, scale=3)
random --zipf=1.5 --ranks 30 --view   # chart the probability of ranks 1 through 30
random --binomial=625 --probability=0.27 --view # chart successes in 625 trials
random --cauchy --location=-2 --scale=3 --view # shift and scale heavy tails
random --student-t=7.5 --scale=0.5 --view     # tune tail weight with degrees of freedom
random --edge-biased -1000..1000 -c 10      # test boundaries and nearby values
random --log-uniform 1..1048576 -c 10       # sample sizes across many scales
random --log-uniform 3..1024 --view --utf8  # see the mass for that exact range
random --exponential --precision 6  # truncate fractional output to 6 places
random -d --seed 42 -c 5            # 5 reproducible numbers
state=$(random -d --seed 42 d20 2>&1 >/dev/null)
random --resume "$state"             # continue at the next die roll
printf '%s\n' "$state" | random --state - --count 10
random --true-random -b -c 32       # force entropy even if DRANDOM_SEED is set
drandom --seed 0 -b | head -c 8192 | sha256sum # reproducible byte-stream prefix
drandomr --seed 42 --stream d20 | head -n 10 # reproducible die-roll prefix
random --hex -c 5                   # 5 hex values
printf 'a\nb\nc\n' | random --choose
printf %s Peter | random --shuffle --delimiter '' # byte-wise: e.g. ePert
printf 'rare:1,common:10' | random --weighted --delimiter ','
packet=$(random --seed 42 --count 3 d20 --state-stdout)
state=$(printf '%s\n' "$packet" | tail -n1)
```

Run `random -h` for the full option list.

### Continuation state

Generated values stay on stdout. A deterministic invocation writes one JSON
state object to stderr after stdout has been flushed:

```json
{"sv":3,"rv":"0.4.0","seed":"0x000000000000000000000000000000000000000000000000000000000000002a","next_pos":"12","args":{"distribution":"uniform","range":"1..20","count":"3","encoding":"text","delim":"\n"},"notices":[],"warnings":[]}
```

`next_pos` is a decimal string containing the next BLAKE3 XOF byte position,
not an output-item counter. That distinction preserves exact continuation when
rejection sampling or a nonlinear distribution consumes a variable number of
bytes. Seeking to the known position is O(1); deriving the Nth distributed
value from only a seed generally requires replaying the preceding values.

The state deliberately contains no copy of stdout's `value` or `values`.
Numbers in `args` are strings so a JSON parser cannot mutate exact decimals
through IEEE-754 conversion. `sv` is the enforced state/stream compatibility
version and must change when serialized semantics change; `rv` is the
informational producer application version and is not a compatibility gate.
Notices and warnings are arrays, and errors use an
`error` object in the same stderr JSON envelope. Successful true-random calls
with no notice or warning leave stderr empty. Input state must be valid UTF-8;
stdin state is capped at 1 MiB, and structural depth/member limits reject
pathological JSON before it can exhaust a parser stack or monopolize the CLI.
Schema 3 retains the short semantic keys `op` and `delim`. Version 0.4.0 replaces
Box–Muller with fixed-point Ziggurat in all five cores: seeded normal, normalized
integer, log-normal and beta outputs change together. Raw BLAKE3 bytes and the
other distribution streams do not change. Older continuation schemas are
rejected rather than silently replayed with a different sampler. Restart from
a seed to obtain the new sequence; keep an older release to replay its sequence.
See the [sampler contract](docs/specs/2026-10-08-ziggurat-stream-v3.md) for the
bit layout, rejection rules and verification limits.

For shell loops that only need to advance state, the redirection order below
captures stderr while discarding stdout:

```sh
state=$(random -d --seed 42 d20 2>&1 >/dev/null)
state=$(random --resume "$state" 2>&1 >/dev/null)
```

When redirecting file descriptors is awkward, `--state-stdout` keeps the
ordinary payload first and writes the same compact state as the final stdout
line. It implies deterministic mode, obtains and reports an OS seed if none is
supplied, conflicts with `--true-random`, and requires `--hex` or `--base64`
with binary output because raw bytes cannot safely share a line protocol.

To resume a stdin population operation, pass the state inline so stdin remains
available for the population:

```sh
printf 'red\ngreen\nblue\n' | random --choose --state "$state"
```

Fractional distributions print 18 deterministic decimal places by default.
Use `--precision N` or its `--truncate N` alias to truncate (never round) to
0–18 places; integer and binary stream semantics are unchanged.

### Continuous output

Across all implementations, `-b`/`--binaryoutput` without a count keeps
streaming until its consumer closes, an I/O error occurs, or a deterministic
cursor reaches its shared 2^53-byte limit. This replaces the old implicit
1,024-byte count. Use `-c 1024` to retain that finite behavior. This policy is
the same at a terminal and in a pipe; use `--hex` or `--base64` if viewing bytes
at a terminal.

Numeric output still defaults to one value. Add `--stream` for continuous
uniform or alternate-distribution samples. An explicit `-c N` always supplies
a finite cap, including zero, even with `--stream`. Resumed state inherits its
finite `args.count` unless `--stream` overrides it; an explicit CLI count
still wins. `--stream` is an invocation policy, not a new state field.
It rejects `--choose`, `--shuffle`, and `--weighted`, whose population
operations remain finite.

Raw, hex, base64, and text generation use bounded buffers independent of count
or stream length. LuaJIT bulk chunks are at most 48 KiB; compiled adapters use
at most 64 KiB. Continuous sampled-byte chunks hold 96 values to bound
first-output latency, while finite requests keep their existing chunk sizes.
Base64 preserves incomplete quanta between chunks; padding and the final
encoded-output newline appear only on finite completion. Stdin population
operations still retain their input and are not covered by this bound.

Geometric binary output is a stream of unsigned LE BLIP integers, not one byte
per sample. Its memory bound is per sample: a very sparse probability requires
more result bytes, but memory does not grow with total count or stream length.

A closed consumer exits quietly (success or conventional POSIX SIGPIPE status
141). Other I/O or entropy failures return a nonzero status and structured
JSON on stderr. Failed or interrupted streams do not publish a successful
continuation state. Buffered generation can run ahead of a consumer, so a
truncated pipe is not a delivery-aware cursor checkpoint. Use a finite count
to obtain exact resumable metadata; unbounded `--state-stdout` is rejected
because it cannot provide a final state line. Known finite direct-byte
requests crossing the cursor limit reject before emitting any prefix.

There is no additional entropy-based throttle. The OS source controls
initialization waits; pipe backpressure controls output speed. Artificial
pacing would not improve randomness or make a predictable seed secure.

Distribution-qualified help is order-independent: for example,
`random --normalized --help` and `random --help --normalized` show the normal
curve. The CLI sends its embedded PNG directly through the Kitty graphics
protocol without a temporary file in Kitty and Ghostty. WezTerm uses a
code-generated Sixel rendering of the same plot. Automatic mode always uses
the scrollback-stable UTF-8 Braille fallback inside tmux: terminal image
placements can disappear when scrolling even when tmux and the outer terminal
both advertise a supported protocol. Set
`RANDOMZ_CHART_TYPE=utf8|kitty|sixel` to override automatic selection.
`--utf8` (also `--utf8-graphics`), `--kitty`, and `--sixel` override the environment for one
distribution-help or `--view` invocation; if repeated, the last renderer flag
wins.

`--view` requires exactly one alternate distribution, generates no random
bytes, and prints only that distribution's parameter summary and chart. Normal
and log-normal accept `--mean` and `--stddev`; either normal parameter can be
supplied independently and the omitted one defaults to mean 0 or standard
deviation 1. Exponential accepts `--rate`, Poisson accepts `--lambda` (with
`--mean` retained as an exact alias), and bare `--beta` uses beta parameter 2
while `--beta B` or `--beta=B` replaces it; `--alpha` controls alpha.
Gamma uses shape `K` and rate `R`: `--gamma K --rate R` (defaults 2 and 1).
Its mean is `K/R`, its variance is `K/R²`, and both parsed fixed-point
parameters must be in `[2^-20, 2^21)`. Shape 1 has the exponential law but
does not produce the same seeded sequence as `--exponential`. Gamma reuses
beta's existing unit-rate draw and divides once by the requested rate.
For lifetime and latency models, Weibull uses shape `K` and scale `S`:
`--weibull K --scale S` (defaults 2 and 1). Shape is in `[2^-3, 2^21)`
and scale in `[2^-20, 2^21)` after fixed-point parsing. Each draw reads one
four-byte word and evaluates `S * (-ln(U))^(1/K)`. Shape 1 and scale 1
exactly match the existing rate-1 exponential stream, including its cursor.
For heavy-tailed values, `--pareto K --scale S` samples Pareto Type I on
`[S, ∞)` (defaults 2 and 1). The supported fixed-point domain is
`1 ≤ K < 2^21` and `2^-20 ≤ S < 2^21`. Each draw uses one four-byte word;
the finite grid cuts off the far tail, and the view ends at the ideal 99th
percentile. For ranks or item popularity, `--zipf S --ranks N` samples the
finite law proportional to `rank^-S` on `1..N` (defaults 1 and 1000;
`1/8 ≤ S ≤ 2` and `1 ≤ N ≤ 2^20`). It prepares at most 21 dyadic block
weights, then draws and rejects candidates in a fixed order. A one-rank
plan returns 1 without consuming any random bytes. Use the sampled integer
rank in text mode; like other sampled binary modes, byte output reduces it
modulo 256. The installed C libraries provide a reusable Zipf plan so callers
can prepare once and draw from several independent sources.
Binomial counts successes: `--binomial N --probability P` (defaults 10
and 0.5). Trials must be an integer in `0..2^21`, and probability may
include both endpoints. With zero trials or probability 0 or 1, the
result is certain and consumes no bytes. Larger trial counts are split
using beta order statistics rather than simulating all the trials.
For heavy-tailed outliers, `--cauchy --location L --scale S` defaults to
location 0 and scale 1. `--student-t D --scale S` defaults to 5 degrees of
freedom and scale 1, with location 0. Supported degrees are in `[1, 2^21)`
and scales in `[2^-20, 2^21)`; Cauchy location can be signed and its
nonzero binary exponent must lie in `[-1000000,20]`. Student-t with one
degree of freedom exactly matches a zero-location Cauchy at the same
scale and seed, including byte consumption. Cauchy has no population
mean or variance; `--location` sets its center, not a mean.
Geometric and binomial accept `--probability P` (default `0.5`), including scientific and
exact binary-power syntax such as `1e-20` and `2^-100`.
Parameter options accept both `--name value` and `--name=value`. Distribution-qualified
`--help` deliberately keeps showing the frozen default chart even when
parameter tokens are also present. Both chart types show numerical axis bounds
and quarter-span ticks. The vertical scale is relative to the plotted peak.
Labels are rounded for readability; at extreme scales, the x-axis legend
gives a common power-of-two multiplier. For example, `--exponential --rate 4
--view --utf8` shows the same auto-scaled shape as rate 1 over a narrower
domain, from 0 to 1.5 instead of 0 to 6.

Uniform and range-scaled normal modes accept at most one atomic integer range:
`M-N` and `M..N` include both endpoints, while Ruby-style `M...N` excludes N.
For die rolling, `dN` is an exact alias for `1..N`, so `random d6`,
`randomz d20`, and `randomr d100` select uniformly from the corresponding die
faces. `N` must be a positive whole number no larger than 2^53. The default
remains `0..99`. The former one/two bare endpoint grammar is not accepted.
Ranges are rejected where a distribution's own parameters determine its
output, including custom-parameter normal mode.

For stdin operations, an empty `--delimiter ''` means individual input bytes,
not Unicode code points: choose returns one byte and shuffle permutes all bytes
before writing one final newline. It deliberately preserves whitespace, NUL,
and invalid UTF-8. Weighted input rejects an empty delimiter because its
`value:weight` records cannot be represented byte-by-byte.

`--test` runs the shared Bash contract suite. Nix installations close over its
tool dependencies; manual Zig and Windows installations require Bash plus the
common Unix command-line tools used by the suite.

### Entropy and persistence

True-random mode uses `getrandom` on Linux, Solaris, and illumos;
`arc4random_buf` on Apple and the BSDs; `BCryptGenRandom` on Windows; and
`getentropy` on other Unix platforms that provide it. An exact-read
`/dev/urandom` fallback is used only when the selected Unix kernel API reports
that it is unavailable. Any other source error, policy denial, or short read
fails closed. `--random-source PATH` selects an explicit byte source, chiefly
for deterministic testing; `--no-wait` requests `GRND_NONBLOCK` on a
`getrandom` backend.

#### Physical dice seeds

`random` (LuaJIT or canonical Zig), `randomz`, and `randomr` accept
`--dice 5d20` to mix exactly five d20 faces with 32 fresh OS bytes. If the OS
read fails, generation fails. Rolls are read from the controlling terminal;
separate faces by whitespace and finish with a blank line. For automation,
`--dice-source PATH` accepts a complete transcript from an explicit file or
pipe path. Roll values are never command-line arguments and never appear in
sample output or JSON metadata. The terminal itself may echo input, so use an
unlogged terminal. Ordinary stdin remains available to `--choose`,
`--shuffle`, and `--weighted`.

Decide the order before rolling: use one die sequentially, or predeclare a
color/position order. Also decide how to handle a cocked or off-table die
before starting; do not selectively reroll valid outcomes. `--dice-unordered`
sorts faces deliberately and credits the lower min-entropy of the resulting
multiset. `--dice-only 60d20` makes the absence of OS entropy explicit and must
reach at least 256 nominal bits under the ideal independent-fair-dice model.
Neither this calculation nor hashing can guarantee the quality of actual rolls.
The replay seed appears in normal continuation JSON: treat it as a secret if
the original stream must remain unpredictable. The Lean, Roc and Bend CLIs
can replay that seed with `--seed`; they do not collect dice transcripts.

The Apple, FreeBSD, OpenBSD, and NetBSD C frontends are cross-compile gated on
x86_64 and aarch64. Zig 0.16 does not supply usable cross-link sysroots for
DragonFly or illumos. Build `nix build .#random-zig-amd64-unix-kit`, copy the kit
to the target, and run `./qualify /absolute/new/output-directory` with a local
C compiler (`CC=...` if needed). The kit links the same freestanding Zig amd64
archive with the target libc and tests the executable and C ABI on that kernel.
See [native evidence](docs/cross-architecture-evidence.md#zigc-native-dragonfly-and-illumos)
for the tested releases. Oracle Solaris itself has not been executed.

For Rust, the cross-build gate covers Linux aarch64, Windows x86_64/ARM64,
FreeBSD x86_64, and NetBSD x86_64 in addition to native Linux. Rust 1.100.1 does
not distribute standard libraries for OpenBSD or BSD ARM64, so those are
explicit target-library gaps rather than silent skips. Native ARM64 macOS and
Windows workflow legs have passed with architecture-sensitive controls, a
frozen raw stream plus all nonlinear distributions and stdin shuffling, OS
entropy, and the installed CLI self-test.

Backend flags are normalized to numeric `0`/`1` values and tested by value,
never by macro presence. The build rejects zero or multiple selected backends;
the test suite additionally defines disabled backends as `0` and proves they
remain false. Object-symbol checks pin each target to its intended OS API, and
a fault-injection test proves an OS policy denial cannot become a weak or
deterministic fallback.

The CLIs never persist deterministic state. Reusing a seed restarts the same
stream; omitting it emits a replayable JSON state. `--state` and its `--resume`
alias accept that object inline, from `-`, or from stdin when their value is
omitted. Explicit CLI arguments override inherited `args`; `--state` and
`--seed` are mutually exclusive. Because `--choose`, `--shuffle`, and
`--weighted` use stdin for their populations, those operations require state
inline. The LuaJIT CLI uses
`DRANDOM_SEED`; the C/FFI CLI uses `DRANDOMZ_SEED`; the Rust CLI uses
`DRANDOMR_SEED`; the Lean frontend uses `DRANDOML_SEED`; and Roc uses
`DRANDOMROC_SEED`. Each frontend ignores the other implementations' namespaces.
An inherited frontend-specific seed variable makes a plain invocation
deterministic, so security-sensitive callers should use `--true-random`, which
overrides that frontend's environment variable and rejects deterministic flags.

The vendored LuaJIT BLAKE3 implementation is by Egor Skriptunoff. Its header
preserves the author's MIT notice from the verified earlier `pure_lua_SHA`
ancestor and records the chronology, source commits, and the fact that the
LuaJIT-only gist has no separately visible license.

## Install

### Nix (flake)

```sh
nix run github:pmarreck/random                # Canonical implementation (currently Zig/C)
nix run github:pmarreck/random#random-luajit  # LuaJIT oracle only
nix run github:pmarreck/random#random-zig     # C CLI over the Zig core
nix run github:pmarreck/random#random-rust    # Rust CLI
nix run github:pmarreck/random#random-lean    # Lean CLI
nix run github:pmarreck/random#random-roc     # Roc core / C I/O CLI
nix build github:pmarreck/random#random-luajit-lib
nix build github:pmarreck/random#random-zig-lib
nix build github:pmarreck/random#random-rust-lib
nix build github:pmarreck/random#random-lean-lib
nix build github:pmarreck/random#random-lean-proofs # Optional analytic proof layer
nix build github:pmarreck/random#random-roc-lib # Pure Roc import package
nix build github:pmarreck/random#random-roc-ffi # Static/shared C ABI only (Linux)
nix profile install github:pmarreck/random#random-all
```

Each language-specific package closes over only the runtime and build tools
needed by that implementation. Blocking checks prove that `random-luajit`
has no Zig, Rust/Cargo, Lean, or other implementation package among its direct
derivation inputs or transitive installed closure. `random-all` is the explicit
aggregate (five production implementations on Linux, four elsewhere). The
unqualified default and `#random` now follow the tracked `CANONICAL_IMPL`,
currently `zig`; they do not pull in the other language toolchains. The aggregate
uses that same canonical `random`/`nrandom`/`drandom` command family and exposes
the LuaJIT oracle as `random-luajit`. `#randomz`, `#randomr` and `#randoml` remain
aliases for their individual language packages. The experimental Bend outputs
remain separate from `#random-all`.

The original four `*-lib` outputs are independently consumable and contain no CLI:
`random-luajit-lib/lib` holds the Lua modules; `random-zig-lib` exposes the Zig
package source at `src`, the C header at `include/randomz.h`, and static/shared
libraries under `lib`; `random-rust-lib/src/rust/randomr` is a standalone Cargo
path dependency; and `random-lean-lib` supplies source under `src` plus compiled
modules under `lib/lean`. The package gate imports each native-language surface,
and loads the installed shared `librandomz` directly through LuaJIT FFI.

`random-lean-proofs` separately exports `DistributionProofs` sources and compiled
modules, with the pinned mathematical imports needed by them. Ordinary CLI and
core-library packages do not depend on this optional proof closure.

The LuaJIT package exports `drbg` and `distributions` alongside `fixed` and
`blake3`. Add `${random.packages.${system}.random-luajit-lib}/lib/?.lua` to
`LUA_PATH` (with `;;` to retain its defaults), then:

```lua
local drbg = require("drbg")
local fixed = require("fixed")
local seed = string.rep("\0", 31) .. string.char(42) -- canonical 32-byte seed
local rng = drbg.new(seed) -- optional second argument: byte position
local die = rng:range(1, 20)
local bytes = rng:bytes(64)
local unit = rng:uniform_number() -- exact k/2^32 as a Lua number
local mean_m, mean_e = fixed.from_int(0)
local sd_m, sd_e = fixed.from_int(1)
local normal_m, normal_e = rng:normal(mean_m, mean_e, sd_m, sd_e)
local resumed = drbg.from_state(rng:state())
assert(rng:bytes(8) == resumed:bytes(8))
```

Each instance advances its private state. Construction/restoration never changes
caller-supplied tables; `state()` returns a fresh snapshot, `clone()` forks the
current stream, and `with_position(n)` creates a separate positioned stream.
Raw seed material and exported derived keys are sensitive. Lua strings cannot
guarantee secure erasure; callers must protect snapshots and use unpredictable
seed material when unpredictability is required.

Methods include `bytes`, `u32`, `u64`, `range`, `uniform`, `uniform_number`,
`normal_int`, `normal`, `exponential`, `poisson`, `geometric`, `log_normal`, and `beta`.
Fractional distributions return canonical `(mantissa, exponent)` pairs for
`fixed.tostring`; `uniform_number` is the exact binary64 convenience API.
Pass the pairs produced by `fixed.from_int` or `fixed.parse`: nonzero mantissas
must be `int64_t` values, and exponents must be integral Lua numbers. The sampler
domain limits match Rust's public API (beta exponents `-20..20`, log-normal
mean exponent at most 27 and standard-deviation exponent at most 23).
Position/count bounds are whole numbers in `0..2^53`. Lua errors report invalid
arguments before drawing; arithmetic/source errors may follow earlier draws.
The module performs no entropy or terminal I/O: applications supply their seeds.

`geometric` returns a canonical arbitrary-width LE magnitude rather than a
Fixed pair. Use `unsigned_count.to_decimal`/`to_hex`/`to_blip` to format it.
For repeated draws, `geometric.prepare(m,e)` caches parameters and
`geometric.sample(prepared, function(n) return rng:bytes(n) end)` supplies bytes
through a caller-owned source. Rust exports the equivalent `Geometric` and
`UnsignedCount`; Zig's public C ABI returns unsigned BLIP into caller storage.

### Experimental Bend 2

The optional Bend 2 experiment is separate from the five production backends.
It implements its own BLAKE3, checked fixed-point arithmetic, every existing
distribution (including arbitrary-width geometric counts), selection/shuffle,
batch plans and canonical chart models. The C adapter marshals the Bend runtime;
it does not delegate numeric work to Zig/Rust/LuaJIT. The common C I/O frontend
supplies `randomb`, `drandomb` and `nrandomb`, with the same shared Bash CLI and
cross-implementation continuation expectations.

The independently consumable outputs are:

| Flake output | Contents |
| --- | --- |
| `random-bend2` / `randomb` | Stripped CLI and aliases; no compiler or SDK dependency |
| `random-bend2-ffi` | `include/randomb.h`, `lib/librandomb.a` and the shared library; no CLI |
| `random-bend2-lib` | Pure Bend modules in `lib/bend/random/`, generated JS in `lib/javascript/random/` |
| `random-bend2-probe` | Historical narrow byte probe, not a substitute for the full CLI |

For JS, import **one coherent `index.mjs` graph**. Do not mix tagged values from
separately emitted graphs; imported constructor names can differ. For Bend,
copy the installed modules beside the consumer's sources, then import
`./random/Library.bend`: the current compiler validates resolved path components
as module identifiers, which prevents direct symlink imports through Nix store
hashes. The native ABI uses
caller-supplied byte callbacks, exact fixed pairs and BLIP counts, like Zig's.

Native execution is currently verified on x86_64 Linux. Linux aarch64 and
macOS aarch64 have build definitions, not native execution evidence; native
Windows/WASM Bend outputs are not provided. The serial runtime reserves roughly
10 GiB of **virtual** address space; resident memory is bounded separately.
Callbacks may reenter the library, but calls serialize evaluator access. Batch
SIMD requests fall back to scalar. Runtime exhaustion is fail-stop, and wiping
a caller's DRBG does not promise to scrub temporary runtime heap copies. These
are reasons to keep this an explicit experimental output, not a replacement
for the production implementations.

Four implementation laws pass a pinned kernel verdict; these do not prove the
complete CSPRNG, samplers, probability laws or cryptographic security. The
[full evaluation](docs/reports/2026-10-20-bend2-full-evaluation.md) covers
functional/statistical checks, runtime/proof limits and all 403 retained timing
observations. Native Bend's measured normal API costs about 11.6 µs/value,
versus 64.5 ns for Zig and 56.3 ns for Rust in that experiment; buffering and
runtime designs differ. No baseline was approved, and noisy cases remain marked.
The [initial scoped report](docs/reports/2026-10-20-bend2-evaluation.md) preserves
the byte-only checkpoint; [remaining work](docs/plan_context/bend2_evaluation.md)
tracks promotion prerequisites.

`./bm --bend2 --full` measures nine public sampler workloads across native/JS
Bend, Zig, Rust, LuaJIT and Roc, with separate CPU/wall and 1/12-core cases.
`./bm --bend2 --full-cli` measures all six CLIs, including Lean, for 13 output
workloads with whole-process costs included. Payloads stay in RAM/pipes.
The earlier `./bm --bend2` and `--bend2 --cli` narrow comparisons remain available.
Performance history uses an existing writable directory outside the repository;
new observations are not automatically approved baselines.

### Build and run

`./build` builds only the canonical implementation for the current execution
platform, optimized and using Nix by default. Zig remains a pure core with a C
frontend calling its public C ABI; canonization changes command selection, not
the algorithm or any seeded stream.
The canonical Zig CLI retains its backend namespace: use `DRANDOMZ_SEED` and
`RANDOMZ_CHART_TYPE`; LuaJIT's separate seed namespace remains `DRANDOM_SEED`.
Every CLI's one-line `--about` includes its canonical platform, such as
`PF=linux-amd64 VARIANT=musl`. Compiled CLIs report their compilation target,
not runtime target environment variables. LuaJIT reports its execution platform;
macOS omits the inapplicable variant.

```sh
./build                         # Zig/C, host platform, ReleaseFast
./run --seed 42 d20 --count 10   # Ensure a current build and launch that generation
./build canonize rust           # Record intent only; no build or command switch
./build canonize zig            # This repository's selected default
./build --all-implementations    # Every declared host implementation, including Bend
./build --all-platforms          # Canonical implementation's declared platforms
./build --all                    # Both scopes, including required remote/native builders
./build --backend=direct         # Invoke the Zig graph without Nix
./build --debug                  # Explicit Debug product
./build --test                   # Zig ReleaseSafe product and native unit tests
./build --impl zig --variant gnu # Explicit GNU ABI instead of portable Linux musl
```

The short scope aliases are `--all-impls` and `--all-plats`. Scope flags are
independent, order-insensitive and idempotent. `--impl`, `--platform`, `--variant`
and `--profile` select an isolated product without changing `CANONICAL_IMPL`.
Only a successful canonical build publishes the public command set. Unknown,
empty, padded or multiline selections are errors; the file is never shell code.
Repeated canonization preserves the existing file. A failed build or verification
keeps the previous working public commands, and concurrent publishers use a
fail-fast lock with an explicit retry diagnostic.

Build platforms use `linux-amd64`, `linux-arm64`, `macos-arm64`, `mswin-amd64`
and `mswin-arm64`. Compiler triples and Nix system names retain their required
tool spellings. Complete products live at `IMPL-out/PF/[VARIANT/]PROFILE`, with
`gnu`/`musl` omitted entirely on macOS. For example:

```text
zig-out/linux-amd64/musl/ReleaseFast/{bin,lib,include,share,tests}
zig-out/macos-arm64/ReleaseFast/{bin,lib,include,share,tests}
bin/linux-amd64/{random,nrandom,drandom,randomz,nrandomz,drandomz}
```

Nix generations retain GC-root output links under `.nix-out/`; direct builds
use fresh owned trees under `.build-work/`. Direct compilation never writes
through a Nix store link. The publication layer verifies real executable headers
and object/archive structure, retains resources and unknown user files, and
switches the host command set together. Native Windows publication copies
ordinary `.exe` files and adjacent DLL/resources instead of requiring symlinks.
The installed `random --test` has been exercised natively on macOS ARM64 and
Windows AMD64, including publication to a case-insensitive Windows filesystem.
The Windows loader also resolved public C ABI entry points in the copied DLL,
and an external caller reproduced a 64-byte LuaJIT oracle vector through it.
On Windows, running the self-tests requires Git Bash and the Bash suite's tools
(including `bc`); ordinary random generation does not. Windows ARM64 is
cross-built but has not been exercised on a native host.

Automatic project PATH discovery should select only `bin/<host-PF>/`, followed
by generic `bin/`. Do not recursively add foreign-platform children, `result/bin`
or flat `zig-out/bin`. This project does not modify global shell configuration.
The small generic `bin/random` fallback keeps already-open/cached legacy shells
working, without freshness polling, downloads or Nix evaluation; a fresh PATH
selects the published executable directly. Refresh PATH/rehash after migration.
Unrecognized legacy products remain recoverable and are not deleted.

Other implementations remain runnable at their namespaced product paths. Rust
retains both Windows CPU build targets, including its `gnullvm` ARM64 target.
Lean, LuaJIT, Bend and Roc each have three Unix build definitions.
Some non-Zig foreign builds require a native Nix builder. Missing
required builders fail the requested scope rather than silently reducing it.
Only Zig currently exposes the top-level direct/Debug/ReleaseSafe adapters;
other implementations retain their native commands below and their isolated
Nix release outputs. The build-control tests run through `./test` independently
of the unchanged cross-language numerical/CLI oracles.

### Native graphs and importable libraries

For the LuaJIT oracle, put `luajit/` on PATH; it requires `luajit`. For the C
CLI and static/shared libraries, the direct equivalent on Linux amd64 is
`zig build -Doptimize=ReleaseFast -Dtarget=x86_64-linux-musl --prefix PREFIX`.
Use `nix develop .#zig` for only the Zig build tools. `PREFIX` is a writable
installation tree, not a link into the store. Zig programs consume
the exported `randomz` module from this repository's `build.zig`. `nrandomz` and
`drandomz` are installed aliases;
the Nix package installs them as symlinks. Zig release artifacts are stripped
by default; pass `-Dstrip=false` when a diagnostic release build needs symbols.

For Rust, run `cargo build --locked --release -p randomr-cli`; Cargo emits
`randomr`, and the Nix package supplies `nrandomr` and `drandomr` aliases. Rust
programs can depend on the workspace crate at `rust/randomr` and use `Drbg` as a
`ByteSource` for any exported sampler without involving CLI I/O or formatting.
Nix consumers should pin this flake and use its source-overlay package rather
than add a separate Cargo Git dependency:

```nix
let
  randomrLib = random.packages.${system}.random-rust-lib;
  randomrCargoPath = "${randomrLib}/${randomrLib.cargoPath}";
in # substitute randomrCargoPath into the consumer's vendored path dependency
```

`random-rust-lib` is deliberately source rather than a precompiled `.rlib`:
Rust library artifacts are compiler- and dependency-graph-specific, while the
source overlay compiles within the consumer's Nix-vendored Cargo graph. Its
manifest uses compatible semver ranges so it can share that graph's `libc`,
`zeroize`, `blake3`, and `getrandom` versions; this repository's `Cargo.lock`
retains exact release-build resolution. The MSRV remains Rust 1.97.1; the
builds use the official release pinned in [rust/toolchain-version](rust/toolchain-version)
(currently 1.100.1). `nix develop .#rust` exposes that Cargo, rustc, rustfmt,
and Clippy. Each cross compiler and its host/target standard libraries come
from the same release. The release profile uses Cargo's `strip = "symbols"`.

On Linux and Apple ARM64, Roc has three separate outputs: `.#random-roc` supplies only the CLI
family, `.#random-roc-ffi` supplies `include/randomroc.h` and static/shared
`lib/librandomroc` artifacts, and `.#random-roc-lib` exports the pure source package under
`lib/roc/random/main.roc`; its closure contains neither a compiler nor a CLI.
Declare that path as a Roc package dependency and import its exported modules,
for example `import random.Drbg` and `import random.Geometric`. The core uses
explicit caller-owned state and pure byte-request continuations, with integer
math and arbitrary-width geometric counts. `import random.Decimal` supplies
ASCII decimal/safe-integer parsing, geometric decimal/scientific/`2^N`
probabilities and CLI-facing output truncated to 0–18 fractional places.
`import random.Chart` provides a pure sampled curve model: relative heights
from 0–65535, exact Fixed axis bounds and a stem-rendering hint. Its terminal
encoders are I/O adapters over that model. `import random.Batch` supplies
bounded sequential normal-integer plans; `import random.Selection` owns weight
admission, weighted selection and Fisher-Yates index permutations.
`nix develop .#roc -c bash tests/roc_core_test` runs its native kernel
differentials; `nix build .#checks.x86_64-linux.roc-core` additionally checks
installed-package imports, a source-overlay consumer, and a real custom-platform
shared library through LuaJIT FFI. The native platform fixture checks exact
numeric/DRBG/sampler results, owned-byte transport, allocation canaries and ELF
RELRO protections. `nix build .#checks.x86_64-linux.roc-native` exercises the
installed production C ABI through LuaJIT FFI, a static consumer with reentrant
and concurrent callbacks, and the same Bash CLI oracle used by every backend.
Both Roc library outputs enforce empty runtime reference sets: consumers do
not inherit a compiler or CLI. The public ABI documents allocation/error
semantics, arbitrary-width BLIP counts, and 0–18-place decimal formatting.
Its AUTO batch mode is currently scalar, with no prefetch or SIMD promise.
On Linux the archive is non-PIC; use a static consumer or `-no-pie`, or link
the PIC shared library for a PIE/shared consumer. The Linux CLI is a stripped
static ELF; the Mac CLI links the core archive and Apple's libSystem, with a
separate `librandomroc.dylib` for dynamic consumers. Compiled packages include
upstream Roc's UPL notice; the Linux-only static CLI also includes musl's
copyright/license notice. The project's own source remains MIT.
LuaJIT consumers supplying Lua entropy callbacks must keep their foreign-call
boundary out of JIT compilation; see [LuaJIT's callback rules](https://luajit.org/ext_ffi_semantics.html#callback).
Native CLI and C ABI execution were verified on Linux x86_64/ARM64 and macOS
ARM64. On Mac, build `.#checks.aarch64-darwin.roc-native` and
`.#checks.aarch64-darwin.roc-core` for the same CLI oracle, independent C ABI
consumers and actual installed Roc package imports. Mac uses the official
`2026-11-30-67e986d` nightly and its matching glue source. The separate Linux
compiler carries a small ELF pointer-constant section patch with
negative/positive object-writer tests for x86_64 and aarch64 emission.

For Lean, `(cd lean && lake build)` with Lean 4.30.0 builds and checks the
importable `Randoml` library. Build the byte-preserving production executable
with `lean/build-owned-cli PREFIX/bin/randoml`, using a fresh writable prefix
rather than a published Nix link; no Zig binary or library is
used by that command. The dedicated `.#randoml` Nix package installs only the
Lean executable, `nrandoml`/`drandoml` aliases, and its self-test surface.
`build-owned-cli` strips the linked production executable; ordinary Lake
library/development builds retain their diagnostic information.

The Zig graph also emits `PREFIX/bin/randomz-wasi.wasm`, a WASI Preview 1 reactor
module. It exports memory, the public deterministic `randomz_*` ABI, and
`randomz_wasi_fill(ptr, len)`, which returns `RANDOMZ_OK` on success and
`RANDOMZ_ENTROPY_ERROR` if the host's `random_get` fails. A browser can host
the module through a WASI shim whose randomness implementation calls Web
Crypto `crypto.getRandomValues`; the module never substitutes `Math.random`
or an internal deterministic fallback. The Nix package installs the module as
`lib/randomz-wasi.wasm`.

### C API quick start

The seed material is exactly 32 bytes; CLI decimal/hex parsing is a frontend
convenience. State is caller-owned, must be externally synchronized, and a
copy or process fork clones the future stream.

```c
#include <randomz.h>

uint8_t seed[32] = {0};
uint8_t bytes[32];
randomz_drbg rng;
seed[31] = 42;
if (randomz_drbg_init(&rng, seed) != RANDOMZ_OK ||
    randomz_drbg_fill(&rng, bytes, sizeof bytes) != RANDOMZ_OK)
    return 1;
randomz_drbg_zeroize(&rng);
```

Compile an installed static library with
`cc app.c -I$prefix/include $prefix/lib/librandomz.a -o app`. Samplers accept a
`randomz_fill_fn`; returning a known `randomz_status` preserves that error.
[tests/randomz_abi_test.c](tests/randomz_abi_test.c) is the exhaustive consumer
example, including state replay, fixed-format parameters, every sampler, and
error handling. Windows builds produce `randomz.lib`.

For frequent small draws, opt into `randomz_buffered_drbg` and the matching
`randomz_buffered_drbg_*` functions. Its 1-KiB byte cache amortizes BLAKE3 setup;
requests of 1 KiB or more still use direct bulk generation. The context is
1,080 bytes on the supported ABIs, versus 40 bytes for the unchanged
`randomz_drbg`. To use it with a sampler, provide a `randomz_fill_fn` adapter
that calls `randomz_buffered_drbg_fill(context, out, count)`. The Zig/C CLI
uses this buffered API; Rust's `Drbg` uses the same private cache automatically.

Prefetching never advances the logical byte position. Both APIs export only
the key and the consumed-byte cursor, so existing continuation states and
cross-language replay remain identical. Use the buffered setters for seeking
or rekeying; do not modify the nested unbuffered state directly. Treat the
cache as sensitive, do not serialize it, and call
`randomz_buffered_drbg_zeroize` before releasing its storage. Rust wipes its
key and cached bytes on drop. Neither implementation starts a worker thread.

### Batched normalized sampling

The Zig/C and Rust CLIs automatically batch range-scaled normal integers
(`--normalized`, including binary output). Rust automatically uses exact
AVX2 fixed-point arithmetic on supported x86_64 CPUs to map four completed
Ziggurat candidates to the integer range. Zig defaults to scalar arithmetic:
final paired measurements showed only a small gain, with inconsistent earlier
results. Its library
offers explicit SIMD opt-in for callers to benchmark on their own machines.
Other CPUs use scalar arithmetic. Sampling and rejection stay
sequential: single-value calls and every batch partition preserve the current
schema-3 sequence. The Ziggurat migration itself changes the older sequence.
Custom `--mean`/`--stddev` and other distributions retain their scalar paths.

Library users opt in with their own output buffer:

```c
int64_t values[256];
size_t written;
int status = randomz_normal_int_batch(fill, context, 1, 20,
    values, 256, &written, RANDOMZ_BATCH_AUTO);
/* On error, values[0..written) is the completed prefix; the suffix is untouched. */
```

Use `RANDOMZ_BATCH_SIMD` to request Zig's runtime-guarded AVX2 path, with portable
scalar fallback; `RANDOMZ_BATCH_AUTO` and `RANDOMZ_BATCH_SCALAR` currently select
scalar arithmetic. This dispatch choice does not change generated values.
Both scalar and batch APIs require `-2^53 <= start <= end <= 2^53`. Within that domain,
the callback observes the same ordered read requests as repeated scalar calls,
including requests that fail. Wider bounds fail before consuming bytes or
changing output. Out-of-range normal candidates are rejected before integer
conversion; they are never clamped into an endpoint.

```rust
let mut values = [0_i64; 256];
drbg.normal_int_batch(1, 20, &mut values)?;
```

Rust's method selects AVX2 at runtime on std-enabled x86_64 builds; its free
`randomr::normal_int_batch(&mut source, 1, 20, &mut values)` function is the
scalar option and works with any `ByteSource`. `BatchError` supplies `written`
and the underlying error. Rust replays a failing speculative DRBG group
scalarly to preserve the exact failure cursor; external entropy sources use
the non-speculative scalar entry.

Both APIs use constant scratch space, retain no samples between calls, and
start no threads. Callers may use any buffer length, including zero. Invalid
bounds are rejected even for empty buffers. See the
[current production measurements and validation](docs/reports/2026-10-08-ziggurat-production.md)
for results and scope.

## Development

A dev shell with LuaJIT and the test tooling is provided:

```sh
direnv allow      # or: nix develop
./test            # FAST mode (quick, quiet on success)
FAST= ./test      # full statistical run
./stats           # separate, deeper sanity analysis of all available command families
nix flake check   # hermetic CI check (41 Linux suites, but FORCES FAST=1 --
                   # kernel_jit_diff's 60000-iteration deep JIT differential
                   # is deep-mode-only by design and is SKIPPED here, not run;
                   # run `FAST= ./test` locally for the full non-FAST suite)
```

`./test` runs every suite under `tests/` (official BLAKE3 vectors, an independent
Zig DRBG reference check, the same 85-check Bash CLI contract and complete
186-case frontend matrix against all five implementations on Linux, a
100-output byte-exact five-way help/chart contract, Rust
mutation/downstream-library controls, a C-compiled public-ABI conformance
test, Lean trust-zero elaboration/frozen vectors/proof axiom audits, analytic
distribution certificates and production mutation controls, isolated
Zig-package reconstruction, 11-target Zig cross-compilation
(including Windows ARM64), Wine-executed Windows x86_64 parity, kernel unit
tests, golden vectors, geometric exact-rational and direct LuaJIT-FFI controls,
the `bc` sweep, the all-directions continuation
matrix, and the deep-mode-only JIT differential).
Set `RANDOM_TEST_CLI` to
run `tests/random_test` or `tests/drbg_test` against another compatible binary.
Run `CANDIDATE_CLI=/path/to/cli CANDIDATE_KIND=lean tests/frontend_differential`
for the complete shared CLI acceptance path; the kinds are `luajit`, `zig`,
`rust`, `lean`, and `roc`.
The suites are hermetic and concurrency-safe.
Cold `./test` and Nix runs are dominated by ReleaseFast compilation and the
multi-target artifact gates, not by the pure arithmetic checks themselves.

On x86_64 Linux, `TMPDIR=/dev/shm ./verify-kani` runs the optional, pinned
21 Kani constructor and bounded arithmetic, DRBG, range and batch contracts, each
with a named deliberately failing control. It uses a separate Nix toolchain;
ordinary builds and tests do not require Kani. The [contract report](docs/reports/2026-09-30-kani-contracts.md)
states exact domains, modeled primitives, resource measurements and remaining
proof gaps; the [original constructor POC](docs/reports/2026-09-24-kani-poc.md)
preserves its earlier baseline. These are not whole-library or CSPRNG-security proofs.

`./stats` is intentionally separate from the correctness suite. It streams raw
bytes and distribution samples without writing them to disk, checks obvious
bias/shape failures, and first proves its thresholds reject deliberately bad
generators. Use `./stats --lua`, `./stats --c`, `./stats --rust`, `./stats --lean`, `./stats --roc`, or
`./stats --cli PATH`; `FAST=1`
reduces sample sizes. A pass is a statistical smoke test, not a cryptographic
security certification. The sensitivity set rejects eight deliberately bad
generators: an all-zero byte stream plus constant uniform, normal,
exponential, Poisson, geometric, log-normal, and beta samples. Geometric checks
also cover ideal PMF bins, survival/memorylessness, and sparse-count low bits.

`./bm` compares release-built LuaJIT, Zig/C, Rust, Lean, and Linux Roc command payloads
over raw, encoded, uniform, and every nonlinear distribution. Before timing,
it streams every seeded workload through SHA-256 and requires matching digests
across all available packaged CLIs and the unwrapped Rust payload; generated bytes
are never written to disk. Rust timing bypasses only the Nix
Bash wrapper that makes installed `--test` self-contained, so wrapper startup
is not misreported as core computation. Hyperfine runs with `--shell=none`, so
no shell participates in a measured invocation. The full suite emits 8 MiB or
20,000 samples per process, amortizing the remaining loader and CLI startup;
this is deliberately a direct-process throughput benchmark rather than a
single-draw latency benchmark. Measurements, timing-surface identity, exact
executable hashes, and the tool versions visible to the harness append to
`benchmarks/<machine-id>.ndjson`. Prior results on the same machine, argument
set, and timing surface provide a two-sided ±15% review threshold: regressions
are loud, and surprising speedups are flagged in case work disappeared. Use
`--quick` for a short run or `--check` for only the cross-implementation proof.
The Lean row measures the independent compiled Lean implementation. Its native
code handles only the approved byte/I/O boundary; timed DRBG, arithmetic, and
distribution work is Lean-owned.

`nix develop -c ./bm --simd` runs the separate x86_64 Zig/Rust fixed-point AVX2
experiments. Add `--check` to run their exact-pair controls and cross-language
SHA-256 comparison without timings. The runner builds every module in release
mode, records wall/CPU samples in `benchmarks/fixed-simd.ndjson` (override with
`BM_SIMD_RESULTS_FILE`), and retains compiler artifacts under `$TMPDIR` for
inspection. These host-native prototypes are not linked into the shipped
libraries or CLIs. Results and integration limits are recorded in the
[throughput report](docs/normalized-throughput-2026-09-06.md#fixed-point-simd-experiments).

Lean CLI parity is currently executed on x86_64 Linux. The repository's
multi-architecture contract is independently measured by the established
LuaJIT/Zig/Rust matrix; native Lean digest legs for aarch64 Linux/macOS and a
supported Windows Lean toolchain remain tracked in `PLAN.md` rather than being
claimed from source inspection alone.

The Rust compile-time coefficient change was measured before and after on an
AMD Ryzen Threadripper 3990X, using the quick suite's 5,000-sample batches and
CPU time (three measured runs after one warmup):

| Distribution | Rust before | Rust after | Improvement | Rust after vs. Zig |
|---|---:|---:|---:|---:|
| Normal | 30.92 ms | 19.00 ms | 38.6% | 1.14x |
| Exponential | 21.76 ms | 14.72 ms | 32.3% | 1.30x |
| Poisson | 77.51 ms | 39.16 ms | 49.5% | 0.96x |
| Log-normal | 43.67 ms | 26.09 ms | 40.3% | 1.27x |
| Beta | 77.70 ms | 52.05 ms | 33.0% | 1.04x |

Raw, encoded, and uniform control workloads changed by -2.7% to +4.4%, which
supports attributing the nonlinear gains to removal of runtime coefficient
division rather than unrelated machine noise or missing work. Every measured
payload remained byte-identical across LuaJIT, Zig/C, the packaged Rust CLI,
and the unwrapped Rust executable.

## Layout

```
CANONICAL_IMPL      tracked canonical implementation identifier (zig)
build               canonical/scope selection over the native build graphs
run                 current canonical host build plus exact-generation launch
build-support/      build planning, verification and transactional publication
bin/PF/             generated native commands; host PF only belongs on PATH
bin/random          portable fallback for cached/legacy generic-bin shells
luajit/random       independent LuaJIT oracle and CLI (luajit/nrandom, luajit/drandom)
lib/fixed.lua       integer-only soft-float kernel (see Determinism above)
lib/distribution_charts.lua generated embedded PNG/Sixel/Braille help charts
lib/distribution_view.lua runtime parameter-aware curve/raster oracle
src/fixed.zig       independent Zig port of the fixed-point kernel
src/randomz.zig     pure RNG/distribution core and exported C ABI
src/randomz_cli.c   C CLI; accesses the Zig core only through randomz.h
src/distribution_view.c C-side UTF-8/Kitty/Sixel runtime rasterizer
tools/generate_distribution_charts.lua deterministic shared chart generator
include/randomz.h   public caller-owned-state C API
rust/randomr/       importable pure-core Rust library plus isolated entropy module
rust/randomr-cli/   Rust I/O, argument parsing, formatting, and chart frontend
tests/random_test   CLI behavior + statistical distribution suite (bash)
tests/randomz_test  shared later-frontend contract + exact LuaJIT differential matrix
tests/randomr_test  Rust architecture, shared-contract, and two-oracle gate
tests/randomr_mutation_test  proves five Rust acceptance controls can turn red
tests/randomr_bsd_targets  pinned Rust release's distributed BSD-target cross-link gate
tests/randomz_cross_compile_test  Linux/macOS/Windows x86_64/aarch64 build gate
stats               standalone raw/distribution statistical sanity analysis
bm                  five-implementation release benchmark and parity preflight
benchmarks/         per-machine append-only NDJSON benchmark history
tests/fixed_test    unit tests for lib/fixed.lua (bash)
tests/golden_test   verifies committed golden vectors still reproduce
tests/kernel_bc_sweep sweeps the kernel against `bc -l` as an independent oracle
tests/kernel_jit_diff JIT-vs-interpreter differential control (deep mode only)
crossarch           runs the cross-architecture differential (not part of ./test)
tests/cross_arch_diff  cross-arch/libc differential + its sensitivity controls
tests/cross_arch_decimal.lua  payload: parse/tostring/int paths across platforms
tests/cross_arch_controls.lua positive controls that MUST diverge
tests/bless-goldens run deliberately to regenerate golden vectors; never from ./test
tests/golden/       committed golden vectors (integer.txt, dist.txt)
alternates/         earlier reference implementations (nrandombash, nrandomlua)
flake.nix           dev shell, package, and CI check
test                test runner
```

The `alternates/` directory keeps earlier single-distribution implementations
(`nrandombash`, an awk/bash normal generator; `nrandomlua`, a plain-Lua one) for
lineage and benchmarking. They are not installed.

## License

MIT © Peter Marreck

Optional generated Bend artifacts include Bend's Apache-2.0 runtime notice.
The experimental proof kernel also carries Lean's license and third-party
notices. These are installed alongside those artifacts under `share/licenses`.
