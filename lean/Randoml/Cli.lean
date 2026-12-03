import Randoml.Chart
import Randoml.GeneratedCharts
import Randoml.Decimal
import Randoml.CliOptions
import Randoml.CliSource
import Randoml.State
import Randoml.Shuffle

namespace Randoml.Cli

open Randoml
open Randoml.Fixed
open Randoml.CliOptions

def version := "0.4.0"
def streamChunk : Nat := 65535

inductive Generated
  | integer (value : Int)
  | fixed (value : Value)
  | count (value : Nat)

def writeBytes (stream : IO.FS.Stream) (bytes : ByteArray) : IO Unit :=
  stream.write bytes

def jsonQuote (value : String) : String := Id.run do
  let hex := "0123456789abcdef".toUTF8
  let mut output := ByteArray.empty.push 34
  for byte in value.toUTF8.data do
    match byte with
    | 34 => output := output.push 92 |>.push 34
    | 92 => output := output.push 92 |>.push 92
    | 8 => output := output.push 92 |>.push 98
    | 9 => output := output.push 92 |>.push 116
    | 10 => output := output.push 92 |>.push 110
    | 12 => output := output.push 92 |>.push 102
    | 13 => output := output.push 92 |>.push 114
    | byte =>
        if byte.toNat < 32 then
          output := output.push 92 |>.push 117 |>.push 48 |>.push 48
            |>.push (hex.data.getD (byte.toNat / 16) 48)
            |>.push (hex.data.getD (byte.toNat % 16) 48)
        else
          output := output.push byte
  output := output.push 34
  pure ((String.fromUTF8? output).getD "")

def errorJson (message : String) : String :=
  "{\"sv\":3,\"rv\":" ++ jsonQuote version ++
    ",\"error\":{\"code\":\"usage\",\"message\":" ++ jsonQuote message ++
    "},\"notices\":[],\"warnings\":[]}\n"

def byteHex (bytes : ByteArray) : String := Id.run do
  let alphabet := "0123456789abcdef".toUTF8
  let mut output := ""
  for byte in bytes.data do
    output := output.push (Char.ofNat (alphabet.data.getD (byte.toNat / 16) 48).toNat)
    output := output.push (Char.ofNat (alphabet.data.getD (byte.toNat % 16) 48).toNat)
  pure output

def intHex (value : Int) : String :=
  if value < 0 then "-" ++ String.ofList (Nat.toDigits 16 value.natAbs)
  else String.ofList (Nat.toDigits 16 value.toNat)

def envPresent (name : String) : BaseIO Bool := do
  pure ((← IO.getEnv name).any fun value => !value.isEmpty)

def envEquals (name expected : String) : BaseIO Bool := do
  pure ((← IO.getEnv name).any fun value => value.toLower = expected.toLower)

def explicitRenderer (arguments : Array ByteArray) : Option Chart.Renderer := Id.run do
  let mut result := none
  for raw in arguments do
    if let some argument := String.fromUTF8? raw then
      match argument with
      | "--kitty" => result := some .kitty
      | "--sixel" => result := some .sixel
      | "--utf8" | "--utf8-graphics" => result := some .utf8
      | _ => pure ()
  pure result

def selectRenderer (arguments : Array ByteArray) : IO (Except String Chart.Renderer) := do
  if let some renderer := explicitRenderer arguments then return .ok renderer
  if let some requested := ← IO.getEnv "RANDOMZ_CHART_TYPE" then
    if !requested.isEmpty then
      return match requested.toLower with
        | "utf8" => .ok .utf8
        | "kitty" => .ok .kitty
        | "sixel" => .ok .sixel
        | _ => .error "RANDOMZ_CHART_TYPE must be utf8, kitty, or sixel"
  if !(← (← IO.getStdout).isTty) ∨ (← envPresent "TMUX") then return .ok .utf8
  if (← envPresent "WEZTERM_PANE") ∨ (← envPresent "WEZTERM_EXECUTABLE") ∨
      (← envEquals "TERM_PROGRAM" "WezTerm") then return .ok .sixel
  if (← envEquals "TERM" "xterm-kitty") ∨ (← envPresent "KITTY_WINDOW_ID") ∨
      (← envPresent "GHOSTTY_RESOURCES_DIR") ∨ (← envEquals "TERM_PROGRAM" "ghostty") ∨
      (← envEquals "TERM_PROGRAM" "kitty") then return .ok .kitty
  pure (.ok .utf8)

def chooseParameter (defaults : Bool) (value : Option NamedFixed) : Option NamedFixed :=
  if defaults then none else value

def firstSome (first second : Option α) : Option α :=
  match first with
  | some value => some value
  | none => second

def chartSpec (mode : Mode) (mean stddev rate lambda alpha beta shape scale probability location : Option NamedFixed)
    (ranks trials : Option Nat) (bounds : Option (Int × Int)) (defaults : Bool) : Chart.Spec :=
  let zero := fromInt 0
  let one := fromInt 1
  let two := fromInt 2
  match mode with
  | .normal =>
      let mean := chooseParameter defaults mean
      let stddev := chooseParameter defaults stddev
      { kind := .normal
        first := mean.map (·.value) |>.getD zero
        second := stddev.map (·.value) |>.getD one
        title := "Normal (Gaussian)"
        parameters := s!"Parameters: mean={mean.map (·.text) |>.getD "0"}, stddev={stddev.map (·.text) |>.getD "1"}." }
  | .exponential =>
      let rate := chooseParameter defaults rate
      { kind := .exponential, first := rate.map (·.value) |>.getD one, second := zero
        title := "Exponential"
        parameters := s!"Parameters: rate={rate.map (·.text) |>.getD "1"}." }
  | .poisson =>
      let parameter := if defaults then none else firstSome lambda mean
      { kind := .poisson, first := parameter.map (·.value) |>.getD one, second := zero
        title := "Poisson"
        parameters := s!"Parameters: lambda={parameter.map (·.text) |>.getD "1"}." }
  | .geometric =>
      let parameter := chooseParameter defaults probability
      { kind := .geometric, first := parameter.map (·.value) |>.getD (div one two), second := zero
        title := "Geometric (failures before success)"
        parameters := s!"Parameters: probability={parameter.map (·.text) |>.getD "0.5"}." }
  | .logNormal =>
      let mean := chooseParameter defaults mean
      let stddev := chooseParameter defaults stddev
      { kind := .logNormal
        first := mean.map (·.value) |>.getD zero
        second := stddev.map (·.value) |>.getD one
        title := "Log-normal"
        parameters := s!"Parameters: mean={mean.map (·.text) |>.getD "0"}, stddev={stddev.map (·.text) |>.getD "1"}." }
  | .beta =>
      let alpha := chooseParameter defaults alpha
      let beta := chooseParameter defaults beta
      { kind := .beta
        first := alpha.map (·.value) |>.getD two
        second := beta.map (·.value) |>.getD two
        title := "Beta"
        parameters := s!"Parameters: alpha={alpha.map (·.text) |>.getD "2"}, beta={beta.map (·.text) |>.getD "2"}." }
  | .uniform =>
      { kind := .normal, first := zero, second := one, title := "", parameters := "" }
  | .gamma =>
      let shape := chooseParameter defaults shape
      let rate := chooseParameter defaults rate
      { kind := .gamma
        first := shape.map (·.value) |>.getD two
        second := rate.map (·.value) |>.getD one
        title := "Gamma"
        parameters := s!"Parameters: shape={shape.map (·.text) |>.getD "2"}, rate={rate.map (·.text) |>.getD "1"}." }
  | .weibull | .pareto =>
      let shape := chooseParameter defaults shape
      let scale := chooseParameter defaults scale
      { kind := if mode == .weibull then .weibull else .pareto
        first := shape.map (·.value) |>.getD two
        second := scale.map (·.value) |>.getD one
        title := if mode == .weibull then "Weibull" else "Pareto"
        parameters := s!"Parameters: shape={shape.map (·.text) |>.getD "2"}, scale={scale.map (·.text) |>.getD "1"}." }
  | .zipf =>
      let shape := chooseParameter defaults shape
      let count := if defaults then 1000 else ranks.getD 1000
      { kind := .zipf
        first := shape.map (·.value) |>.getD one
        second := fromInt (Int.ofNat count)
        title := "Zipf"
        parameters := s!"Parameters: exponent={shape.map (·.text) |>.getD "1"}, ranks={count}." }
  | .binomial =>
      let p := chooseParameter defaults probability
      let n := if defaults then 10 else trials.getD 10
      { kind := .binomial
        first := fromInt (Int.ofNat n)
        second := p.map (·.value) |>.getD (div one two)
        title := "Binomial"
        parameters := s!"Parameters: trials={n}, probability={p.map (·.text) |>.getD "0.5"}." }
  | .cauchy =>
      let location := chooseParameter defaults location
      let scale := chooseParameter defaults scale
      { kind := .cauchy
        first := location.map (·.value) |>.getD zero
        second := scale.map (·.value) |>.getD one
        title := "Cauchy"
        parameters := s!"Parameters: location={location.map (·.text) |>.getD "0"}, scale={scale.map (·.text) |>.getD "1"}." }
  | .studentT =>
      let shape := chooseParameter defaults shape
      let scale := chooseParameter defaults scale
      { kind := .studentT
        first := shape.map (·.value) |>.getD (fromInt 5)
        second := scale.map (·.value) |>.getD one
        title := "Student-t"
        parameters := s!"Parameters: degrees={shape.map (·.text) |>.getD "5"}, scale={scale.map (·.text) |>.getD "1"}." }
  | .edgeBiased | .logUniform =>
      let (lo, hi) := bounds.getD (mode.defaultFirst, 99)
      { kind := if mode == .edgeBiased then .edgeBiased else .logUniform
        first := fromInt lo
        second := fromInt hi
        title := if mode == .edgeBiased then "Edge-biased integers" else "Log-uniform integers"
        parameters := s!"Parameters: range={lo}..{hi}." }

def selectedHelpMode (arguments : Array ByteArray) (program : String) : Mode := Id.run do
  let mut selected := if normalInvocation program then Mode.normal else .uniform
  for raw in arguments.extract 1 arguments.size do
    if let some argument := String.fromUTF8? raw then
      let candidate : Option Mode := match argument with
        | "--normalized" | "-n" => some .normal
        | "--exponential" => some .exponential
        | "--poisson" => some .poisson
        | "--geometric" => some .geometric
        | "--log-normal" => some .logNormal
        | "--beta" => some .beta
        | "--gamma" => some .gamma
        | "--weibull" => some .weibull
        | "--pareto" => some .pareto
        | "--zipf" => some .zipf
        | "--edge-biased" => some .edgeBiased
        | "--log-uniform" => some .logUniform
        | "--binomial" => some .binomial
        | "--cauchy" => some .cauchy
        | "--student-t" => some .studentT
        | _ =>
            if argument.startsWith "--beta=" then some .beta
            else if argument.startsWith "--gamma=" then some .gamma
            else if argument.startsWith "--weibull=" then some .weibull
            else if argument.startsWith "--pareto=" then some .pareto
            else if argument.startsWith "--zipf=" then some .zipf
            else if argument.startsWith "--binomial=" then some .binomial
            else if argument.startsWith "--student-t=" then some .studentT
            else none
      if let some candidate := candidate then
        if selected != .uniform ∧ selected != candidate then return .uniform
        selected := candidate
  pure selected

def printChart (arguments : Array ByteArray) (spec : Chart.Spec) (help : Bool) :
    IO (Except String Unit) := do
  let rendererResult ← selectRenderer arguments
  let .ok renderer := rendererResult |
    return .error (match rendererResult with | .error message => message | _ => "renderer failed")
  let tmux ← envPresent "TMUX"
  let some geometry := Chart.model spec (Chart.renderCapacity renderer) |
    return .error "supplied distribution parameters cannot be charted"
  let some legend := Chart.axisLegend geometry | return .error "chart axis formatting failed"
  let bytes := match renderer with
    | .kitty =>
        let raster := Chart.rasterize geometry
        Chart.encodeKittyPayload raster (Native.base64 (Chart.rawRgb raster)) tmux
    | .sixel => Chart.encodeSixel (Chart.rasterize geometry)
    | .utf8 => Chart.encodeBraille (Chart.layoutDots geometry)
  let stdout ← IO.getStdout
  if help then writeBytes stdout "\n".toUTF8
  writeBytes stdout s!"Distribution: {spec.title}\n{spec.parameters}\n\n".toUTF8
  writeBytes stdout bytes
  writeBytes stdout (legend ++ "\n").toUTF8
  pure (.ok ())

def embeddedKey : Mode → String
  | .normal => "normal"
  | .exponential => "exponential"
  | .poisson => "poisson"
  | .geometric => "geometric"
  | .logNormal => "log_normal"
  | .beta => "beta"
  | .gamma => "gamma"
  | .weibull => "weibull"
  | .pareto => "pareto"
  | .zipf => "zipf"
  | .binomial => "binomial"
  | .cauchy => "cauchy"
  | .studentT => "student_t"
  | .edgeBiased => "edge_biased"
  | .logUniform => "log_uniform"
  | .uniform => ""

def renderEmbeddedKitty (chart : GeneratedCharts.EmbeddedChart) (tmux : Bool) :
    ByteArray := Id.run do
  let payload := chart.pngBase64.toUTF8
  let mut output := ByteArray.empty
  let mut offset := 0
  while offset < payload.size do
    let ending := min (offset + 4096) payload.size
    let finalChunk := ending == payload.size
    let control := if offset == 0 then
      s!"a=T,f=100,t=d,c=56,r=12,C=1,q=2,m={if finalChunk then 0 else 1}"
    else
      s!"m={if finalChunk then 0 else 1}"
    output := output ++ Chart.kittySequence control.toUTF8
      (payload.extract offset ending) tmux
    offset := ending
  for _ in [0:12] do
    output := output ++ "\r\n".toUTF8
  pure output

def renderEmbeddedSixel (chart : GeneratedCharts.EmbeddedChart) : ByteArray := Id.run do
  let mut output := ByteArray.empty.push 27 |>.push 55 |>.push 27 |>.push 80
  output := output ++ "0;1;0q".toUTF8 ++ chart.sixelData.toUTF8
  output := output.push 27 |>.push 92 |>.push 27 |>.push 56
  for _ in [0:12] do
    output := output ++ "\r\n".toUTF8
  pure output

def printEmbeddedChart (arguments : Array ByteArray) (mode : Mode) :
    IO (Except String Unit) := do
  let some chart := GeneratedCharts.get? (embeddedKey mode) |
    return .error "embedded chart is absent"
  let rendererResult ← selectRenderer arguments
  let .ok renderer := rendererResult |
    return .error (match rendererResult with | .error message => message | _ => "renderer failed")
  let tmux ← envPresent "TMUX"
  let rendered := match renderer with
    | .utf8 => chart.fallback.toUTF8
    | .kitty => renderEmbeddedKitty chart tmux
    | .sixel => renderEmbeddedSixel chart
  let stdout ← IO.getStdout
  writeBytes stdout s!"\nDistribution: {chart.title}\n{chart.parameters}\n\n".toUTF8
  writeBytes stdout rendered
  writeBytes stdout (chart.axis ++ "\n").toUTF8
  pure (.ok ())

def printAbout (program : String) : IO Unit := do
  let description := if normalInvocation program then
    "CSPRNG for normal variates with OS entropy or cross-platform-identical deterministic streams"
  else if deterministicInvocation program then
    "Cross-platform-identical deterministic CSPRNG using a seeded BLAKE3 keyed XOF"
  else
    "CSPRNG with OS entropy, cross-platform-identical deterministic streams, and alternate distributions"
  writeBytes (← IO.getStdout)
    s!"{program} v{version} ({← Native.platformName}/{← Native.architectureName}): {description}; {← Native.buildIdentity}\n".toUTF8

def helpText (program : String) : String :=
  String.intercalate "\n" [
    s!"Usage: {program} [options] [dN|M-N|M..N|M...N]",
    s!"       echo 'items' | {program} --choose",
    s!"       echo 'items' | {program} --shuffle",
    "",
    "Cryptographically secure random generator with alternate distributions.",
    "Seeded mode provides cross-platform-identical deterministic streams.",
    "True-random mode uses fresh OS CSPRNG entropy; deterministic mode uses",
    "a seeded BLAKE3 keyed XOF. A public seed is reproducible, not secret.",
    "A positional dN rolls an N-sided die by selecting uniformly from 1..N.",
    "Physical dice seeding (random, randomz, randomr): --dice MdN mixes OS bytes;",
    "--dice-only MdN requires 256 nominal bits. See README for transcript options.",
    "",
    "Distribution charts:",
    "  Add --help to a distribution for its default chart.",
    "  Use --view to plot your parameters without generating samples.",
    "  Charts choose a terminal format automatically; override it with",
    "  --utf8 (or --utf8-graphics), --kitty, or --sixel.",
    "  Examples:",
    s!"    {program} --exponential --help",
    s!"    {program} --exponential --rate 4 --view --utf8",
    s!"    {program} --beta 3 --alpha 1 --view",
    "",
    "Distributions (mutually exclusive):",
    "  (default)           Uniform distribution",
    "  -n, --normalized    Normal (Gaussian) via Ziggurat",
    "      --exponential   Exponential distribution (use --rate)",
    "      --poisson       Poisson distribution (use --lambda or --mean)",
    "      --geometric     Failures before success; default probability 0.5",
    "      --log-normal    Log-normal distribution",
    "      --beta[=B]      Beta distribution; optional B replaces default beta 2",
    "      --gamma[=K]     Gamma distribution; default shape 2, rate 1",
    "      --weibull[=K]   Weibull distribution; default shape 2, scale 1",
    "      --pareto[=K]    Pareto distribution; default shape 2, scale 1",
    "      --zipf[=S]      Finite Zipf distribution; default exponent 1, ranks 1000",
    "      --edge-biased   Integers biased toward bounds, zero and power-of-two edges",
    "      --log-uniform   Positive integers weighted by reciprocal size",
    "      --binomial[=N]  Binomial successes; default trials 10, probability 0.5",
    "      --cauchy        Cauchy distribution; default location 0, scale 1",
    "      --student-t[=D] Student-t distribution; default degrees 5, scale 1",
    "",
    "Stdin operations:",
    "      --choose        Pick one random item from stdin",
    "      --shuffle       Shuffle all items from stdin",
    "      --weighted      Pick from weighted stdin (format: value:weight)",
    "",
    "Options:",
    "  -a, --about         Show a short description",
    "  -b, --binaryoutput  Output binary bytes",
    "  -c, --count N       Output N numbers/bytes (default: 1; -b keeps streaming)",
    "      --stream        Keep streaming; an explicit --count supplies a finite cap",
    "  -d, --deterministic Use the cross-platform-identical BLAKE3 keyed XOF",
    "      --true-random   Force fresh OS/source CSPRNG entropy; ignore DRANDOML_SEED",
    "      --delimiter S   Set delimiter; empty means individual input bytes",
    "      --precision N   Truncate fractional output to 0..18 places (default: 18)",
    "      --truncate N    Alias for --precision",
    "  -h, --help          Show this help message",
    "      --hex           Output as hexadecimal",
    "      --base64        Output as base64 (for binary)",
    "      --seed N|0xHEX  Set unsigned 256-bit integer seed (implies -d)",
    "      --state [JSON|-] Resume from JSON; omitted value or '-' reads stdin",
    "      --resume [JSON|-] Alias for --state",
    "      --state-stdout  Append resumable state as the final stdout line",
    "      --random-source PATH  Read entropy from PATH instead of the OS",
    "      --no-wait       Use nonblocking getrandom; fail if the pool is not ready",
    "      --mean M        Set mean for normal/log-normal; Poisson lambda alias",
    "      --stddev S      Set stddev for normal/log-normal",
    "      --rate R        Set exponential or Gamma rate",
    "      --scale S       Set Weibull, Pareto, Cauchy, or Student-t scale",
    "      --location L    Set the Cauchy location",
    "      --ranks N       Set the number of ranks for finite Zipf",
    "      --lambda L      Set Poisson lambda (clearer alias for --mean)",
    "      --probability P Set geometric or binomial success probability; accepts 1e-20 or 2^-100",
    "      --alpha A       Set alpha for beta distribution",
    "      --test          Run the test suite",
    "",
    "Symlink behavior:",
    "  'nrandoml' -> implies --normalized",
    "  'drandoml' -> implies --deterministic",
    "",
    "Environment variables:",
    "  DRANDOML_SEED     Unsigned decimal or 0x-prefixed seed (implies -d)",
    "  RANDOMZ_CHART_TYPE  utf8, kitty, or sixel; command-line flags override it",
    "",
    "Deterministic mode never persists state. A seed starts at stream position",
    "zero; --state/--resume continues at its exact BLAKE3 byte position.",
    "Deterministic success metadata and all diagnostics are JSON on stderr;",
    "--state-stdout moves success state to the final stdout line.",
    "Without a seed, deterministic mode obtains 32 bytes from OS entropy.",
    "Seeded output, including alternate distributions, is byte-identical",
    "across supported operating systems and CPU architectures.",
    "",
    "Examples:",
    s!"  {program}                    # Uniform random 0-99",
    s!"  {program} d20                # Roll a 20-sided die",
    s!"  {program} -n --mean 50 --stddev 10  # Normal, custom params",
    s!"  {program} -d --seed 42       # Deterministic",
    s!"  state=$({program} -d --seed 42 d20 2>&1 >/dev/null)",
    s!"  {program} --resume \"$state\" # Continue that exact sequence",
    s!"  packet=$({program} --seed 42 --state-stdout d20); state=$(printf '%s\\n' \"$packet\" | tail -n 1)",
    s!"  {program} --hex -c 5         # 5 hex numbers",
    s!"  echo -e 'a\\nb\\nc' | {program} --choose",
    s!"  echo 'rare:1,common:10' | {program} --weighted --delimiter ','"
  ] ++ "\n"

def printHelp (arguments : Array ByteArray) (program : String) : IO (Except String Unit) := do
  writeBytes (← IO.getStdout) (helpText program).toUTF8
  let mode := selectedHelpMode arguments program
  if mode == .uniform then return .ok ()
  printEmbeddedChart arguments mode

def updateEnvironmentSeed (options : Options) : IO (Except String Options) := do
  if options.forceTrueRandom ∨ options.seed.isSome then return .ok options
  let some text := ← IO.getEnv "DRANDOML_SEED" | return .ok options
  if text.isEmpty then return .ok options
  let some seed := parseSeed text |
    return .error s!"DRANDOML_SEED must be an unsigned decimal or 0x-prefixed hexadecimal integer smaller than 2^256, got: {text}"
  pure (.ok { options with seed := some seed, deterministic := true })

def openEntropy (options : Options) : IO Native.EntropySource :=
  Native.sourceOpen (options.randomSource.getD ByteArray.empty) options.noWait

def makeSource (options : Options) : IO (Except String (Options × CliSource.Source)) := do
  if options.deterministic then
    let seed ← match options.seed with
      | some seed => pure seed
      | none => do
          let entropy ← openEntropy options
          CliSource.fillEntropy entropy 32
    let some state := Drbg.init seed | return .error "RNG core failed: invalid seed"
    let some state := state.seek options.position | return .error "RNG core failed: invalid position"
    pure (.ok ({ options with seed := some seed }, .deterministic { seed, state }))
  else
    pure (.ok (options, .entropy (← openEntropy options)))

def generationBounds (options : Options) : Except String (Int × Int × Nat × Bool) := do
  let (start, stop) := options.range.getD (options.mode.defaultFirst, if options.binary then 255 else 99)
  let count := options.count.getD 1
  if options.binary ∧ start < 0 then throw "start value must be >= 0 for binary output"
  if options.binary ∧ stop > 255 then throw "end value must be <= 255 for binary output"
  if options.mode.acceptsRange ∧ start > stop then
    throw "start value must be less than or equal to end value"
  if stop - start ≥ Fixed.clamp then
    throw "an inclusive integer range may contain at most 2^53 values"
  let rangeScaled := (options.mode == .uniform ∨ options.mode == .normal) ∧
    !(options.mode == .normal ∧ (options.mean.isSome ∨ options.stddev.isSome))
  pure (start, stop, count, !options.binary ∧ options.range.isNone ∧ rangeScaled)

def generate (options : Options) (source : CliSource.Source)
    (start stop : Int) (prepared : Option Geometric.Prepared := none) : IO (Except String (Generated × CliSource.Source)) := do
  let one := fromInt 1
  let two := fromInt 2
  match options.mode with
  | .uniform =>
      match ← CliSource.range source start stop with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer value, source))
  | .normal =>
      if options.mean.isNone ∧ options.stddev.isNone then
        match ← CliSource.normalInt source start stop with
        | .error message => pure (.error message)
        | .ok (value, source) => pure (.ok (.integer value, source))
      else
        match ← CliSource.normal source (options.mean.map (·.value) |>.getD Value.zero)
            (options.stddev.map (·.value) |>.getD one) with
        | .error message => pure (.error message)
        | .ok (value, source) => pure (.ok (.integer (roundToInt value), source))
  | .exponential =>
      match ← CliSource.exponential source (options.rate.map (·.value) |>.getD one) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .poisson =>
      let lambda := (firstSome options.lambda options.mean).map (·.value) |>.getD one
      match ← CliSource.poisson source lambda with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer value, source))
  | .geometric =>
      let prepared := prepared.orElse fun _ =>
        Geometric.prepare (options.probability.map (·.value) |>.getD (div one two))
      let some prepared := prepared | return .error "RNG core failed: invalid geometric probability"
      match ← CliSource.geometric source prepared with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.count value, source))
  | .logNormal =>
      match ← CliSource.logNormal source (options.mean.map (·.value) |>.getD Value.zero)
          (options.stddev.map (·.value) |>.getD one) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .beta =>
      match ← CliSource.beta source (options.alpha.map (·.value) |>.getD two)
          (options.beta.map (·.value) |>.getD two) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .gamma =>
      match ← CliSource.gamma source (options.shape.map (·.value) |>.getD two)
          (options.rate.map (·.value) |>.getD one) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .weibull =>
      match ← CliSource.weibull source (options.shape.map (·.value) |>.getD two)
          (options.scale.map (·.value) |>.getD one) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .pareto =>
      match ← CliSource.pareto source (options.shape.map (·.value) |>.getD two)
          (options.scale.map (·.value) |>.getD one) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))
  | .zipf =>
      let some plan := options.zipfPlan | return .error "Zipf parameters are absent"
      match ← CliSource.zipf source plan with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer value, source))
  | .edgeBiased =>
      let some points := options.edgePlan | return .error "edge plan is absent"
      match ← CliSource.edgeBiased source start stop points with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer value, source))
  | .logUniform =>
      match ← CliSource.logUniform source start stop with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer value, source))
  | .binomial =>
      match ← CliSource.binomial source (options.trials.getD 10)
          (options.probability.map (·.value) |>.getD (div one two)) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.integer (Int.ofNat value), source))
  | .cauchy | .studentT =>
      let degrees := if options.mode == .cauchy then one else
        options.shape.map (·.value) |>.getD (fromInt 5)
      match ← CliSource.studentT source degrees
          (options.scale.map (·.value) |>.getD one)
          (options.location.map (·.value) |>.getD Value.zero) with
      | .error message => pure (.error message)
      | .ok (value, source) => pure (.ok (.fixed value, source))

def generatedText (options : Options) : Generated → Except String String
  | .count value => pure (if options.encoding == .hex then String.ofList (Nat.toDigits 16 value) else toString value)
  | .integer value => pure (if options.encoding == .hex then intHex value else toString value)
  | .fixed value =>
      match Decimal.render value options.precision with
      | some text => pure text
      | none => throw "numeric formatting failed"

def emitText (options : Options) (initialSource : CliSource.Source)
    (start stop : Int) (count : Nat) : IO (Except String CliSource.Source) := do
  let stdout ← IO.getStdout
  let prepared := if options.mode == .geometric then
      Geometric.prepare (options.probability.map (·.value) |>.getD (div (fromInt 1) (fromInt 2))) else none
  let mut source := initialSource
  let unbounded := options.count.isNone ∧ (options.binary ∨ options.streaming)
  let mut remaining := count
  let mut first := true
  while unbounded ∨ remaining > 0 do
    if !first ∧ options.delimiter != "\n".toUTF8 then writeBytes stdout options.delimiter
    match ← generate options source start stop prepared with
    | .error message => return .error message
    | .ok (value, next) =>
        source := next
        match generatedText options value with
        | .error message => return .error message
        | .ok text =>
            writeBytes stdout text.toUTF8
            if options.delimiter == "\n".toUTF8 then writeBytes stdout "\n".toUTF8
    first := false
    if unbounded then stdout.flush else remaining := remaining - 1
  if options.delimiter != "\n".toUTF8 then writeBytes stdout "\n".toUTF8
  stdout.flush
  pure (.ok source)

def generatedByte : Generated → UInt8
  | .count value => UInt8.ofNat (value % 256)
  | .integer value => UInt8.ofNat (value % 256).toNat
  | .fixed value => UInt8.ofNat (toIntTrunc value % 256).toNat

def generatedBytes (options : Options) (initialSource : CliSource.Source)
    (start stop : Int) (count : Nat) (prepared : Option Geometric.Prepared := none) : IO (Except String (ByteArray × CliSource.Source)) := do
  if options.mode == .uniform ∧ start = 0 ∧ stop = 255 then
    return ← CliSource.fill initialSource count
  let mut source := initialSource
  let mut bytes := ByteArray.empty
  for _ in [0:count] do
    match ← generate options source start stop prepared with
    | .error message => return .error message
    | .ok (value, next) =>
        source := next
        bytes := match value with
          | .count value => bytes ++ Geometric.unsignedBlip value
          | value => bytes.push (generatedByte value)
  pure (.ok (bytes, source))

def emitBinary (options : Options) (initialSource : CliSource.Source)
    (start stop : Int) (count : Nat) : IO (Except String CliSource.Source) := do
  let stdout ← IO.getStdout
  let prepared := if options.mode == .geometric then
      Geometric.prepare (options.probability.map (·.value) |>.getD (div (fromInt 1) (fromInt 2))) else none
  let mut source := initialSource
  let mut remaining := count
  let mut carry := ByteArray.empty
  let unbounded := options.count.isNone ∧ (options.binary ∨ options.streaming)
  let direct := options.mode == .uniform ∧ start = 0 ∧ stop = 255
  if !unbounded ∧ direct then
    if let .deterministic generator := source then
      if count > maxExactPosition - generator.state.position then
        return .error "RNG core failed: position overflow"
  -- Bound first-output latency for expensive sampled streams; a multiple
  -- of three also prevents base64 padding between complete chunks.
  let chunkLimit := if unbounded ∧ !direct then 96 else streamChunk
  while unbounded ∨ remaining > 0 do
    let mut amount := if options.mode == .geometric then 1 else if unbounded then chunkLimit else min remaining streamChunk
    if unbounded ∧ direct then
      if let .deterministic generator := source then
        amount := min amount (max 1 (maxExactPosition - generator.state.position))
    match ← generatedBytes options source start stop amount prepared with
    | .error message => return .error message
    | .ok (bytes, next) =>
        source := next
        if options.encoding == .hex then writeBytes stdout (byteHex bytes).toUTF8
        else if options.encoding == .base64 then
          let combined := ByteArray.mk (carry.data ++ bytes.data)
          let complete := combined.size - combined.size % 3
          carry := combined.extract complete combined.size
          writeBytes stdout (Native.base64 (combined.extract 0 complete))
        else writeBytes stdout bytes
        if unbounded then stdout.flush else remaining := remaining - amount
  if options.encoding == .base64 ∧ carry.size > 0 then
    writeBytes stdout (Native.base64 carry)
  if options.encoding != .text then writeBytes stdout "\n".toUTF8
  stdout.flush
  pure (.ok source)

def modeName : Mode → String
  | .uniform => "uniform"
  | .normal => "normal"
  | .exponential => "exponential"
  | .poisson => "poisson"
  | .geometric => "geometric"
  | .logNormal => "log-normal"
  | .beta => "beta"
  | .gamma => "gamma"
  | .weibull => "weibull"
  | .pareto => "pareto"
  | .zipf => "zipf"
  | .binomial => "binomial"
  | .cauchy => "cauchy"
  | .studentT => "student-t"
  | .edgeBiased => "edge-biased"
  | .logUniform => "log-uniform"

def asciiWhitespace (byte : UInt8) : Bool :=
  byte = 9 ∨ byte = 10 ∨ byte = 11 ∨ byte = 12 ∨ byte = 13 ∨ byte = 32

def trimBytes (bytes : ByteArray) : ByteArray :=
  Id.run do
    let mut first := 0
    while first < bytes.size ∧ asciiWhitespace (bytes.data.getD first 0) do
      first := first + 1
    let mut ending := bytes.size
    while first < ending ∧ asciiWhitespace (bytes.data.getD (ending - 1) 0) do
      ending := ending - 1
    pure (bytes.extract first ending)

def splitByteSet (bytes delimiters : ByteArray) (trimItems : Bool) : Array ByteArray := Id.run do
  let mut output := #[]
  let mut start := 0
  for index in [0:bytes.size + 1] do
    let separated := index = bytes.size ∨
      delimiters.data.any fun delimiter => delimiter == bytes.data.getD index 0
    if separated then
      let raw := bytes.extract start index
      let item := if trimItems then trimBytes raw else raw
      if item.size > 0 then output := output.push item
      start := index + 1
  pure output

def stripCarriageReturn (bytes : ByteArray) : ByteArray :=
  if bytes.size > 0 ∧ bytes.data.getD (bytes.size - 1) 0 = 13 then
    bytes.extract 0 (bytes.size - 1)
  else
    bytes

def readAllStdin : IO ByteArray := do
  let input ← IO.getStdin
  let mut chunks : Array ByteArray := #[]
  let mut finished := false
  while !finished do
    let chunk ← input.read (USize.ofNat streamChunk)
    if chunk.size = 0 then finished := true
    else chunks := chunks.push chunk
  pure (ByteArray.mk (chunks.map ByteArray.data).flatten)

def readStateStdin : IO (Except String ByteArray) := do
  let input ← IO.getStdin
  let mut chunks : Array ByteArray := #[]
  let mut size := 0
  let mut finished := false
  while !finished ∧ size ≤ State.maxBytes do
    let remaining := State.maxBytes + 1 - size
    let chunk ← input.read (USize.ofNat (min streamChunk remaining))
    if chunk.size = 0 then finished := true
    else
      chunks := chunks.push chunk
      size := size + chunk.size
  if size > State.maxBytes then
    pure (.error "state JSON exceeds 1048576 bytes")
  else if size = 0 then
    pure (.error "--state expected one JSON object on stdin")
  else
    pure (.ok (ByteArray.mk (chunks.map ByteArray.data).flatten))

def readItems (delimiter : ByteArray) : IO (Array ByteArray) := do
  let input ← readAllStdin
  if delimiter.size = 0 then
    pure (input.data.map fun byte => ByteArray.empty.push byte)
  else
    let content := trimBytes input
    if delimiter == "\n".toUTF8 then
      pure ((splitByteSet content "\n".toUTF8 false).map stripCarriageReturn)
    else
      pure (splitByteSet content delimiter true)

def lastColon (bytes : ByteArray) : Option Nat :=
  (List.range bytes.size).foldl (fun found index =>
    if bytes.data.getD index 0 = 58 then some index else found) none

def weightedItem (bytes : ByteArray) : Except String (ByteArray × Nat) := do
  let separator ← optionToExcept
    "weighted item must be in format 'value:weight'" (lastColon bytes)
  let name := bytes.extract 0 separator
  let weightBytes := bytes.extract (separator + 1) bytes.size
  if name.size = 0 ∨ weightBytes.size = 0 then
    throw "weighted item must be in format 'value:weight'"
  if !weightBytes.data.all fun byte => 48 ≤ byte.toNat ∧ byte.toNat ≤ 57 then
    throw "weighted item must be in format 'value:weight'"
  let weightText ← optionToExcept "weighted item weight must contain ASCII digits"
    (String.fromUTF8? weightBytes)
  let weight ← optionToExcept
    "weighted item weight is out of range (must be a whole number no larger than 2^53)"
    (Decimal.parseInt weightText)
  pure (name, weight.toNat)

def stdinOperation (options : Options) (initialSource : CliSource.Source) :
    IO (Except String CliSource.Source) := do
  let mut items ← readItems options.delimiter
  if items.isEmpty then
    return .error (match options.operation with
      | .choose => "no items to choose from"
      | .shuffle => "no items to shuffle"
      | .weighted => "no items for weighted selection"
      | .generate => "stdin operation was not selected")
  let stdout ← IO.getStdout
  match options.operation with
  | .choose =>
      match ← CliSource.range initialSource 1 (Int.ofNat items.size) with
      | .error message => pure (.error message)
      | .ok (choice, source) =>
          writeBytes stdout items[(choice - 1).toNat]!
          writeBytes stdout "\n".toUTF8
          stdout.flush
          pure (.ok source)
  | .shuffle =>
      let mut source := initialSource
      for offset in [0:items.size - 1] do
        let count := items.size - offset
        match ← CliSource.range source 1 (Int.ofNat count) with
        | .error message => return .error message
        | .ok (choice, next) =>
            source := next
            items := Shuffle.swapChoice items count choice.toNat
      for index in [0:items.size] do
        if index > 0 then writeBytes stdout options.delimiter
        writeBytes stdout items[index]!
      writeBytes stdout "\n".toUTF8
      stdout.flush
      pure (.ok source)
  | .weighted =>
      let mut weighted : Array (ByteArray × Nat) := #[]
      let mut total := 0
      for item in items do
        let .ok parsed := weightedItem item |
          return .error (match weightedItem item with | .error message => message | _ => "weighted item failed")
        if Fixed.clamp.toNat - total < parsed.2 then
          return .error "total weighted-item weight must be no larger than 2^53"
        total := total + parsed.2
        weighted := weighted.push parsed
      if total = 0 then return .error "total weighted-item weight must be positive"
      match ← CliSource.range initialSource 1 (Int.ofNat total) with
      | .error message => pure (.error message)
      | .ok (choice, source) =>
          let mut cumulative := 0
          let mut selected := ByteArray.empty
          for item in weighted do
            cumulative := cumulative + item.2
            if selected.size = 0 ∧ choice.toNat ≤ cumulative then selected := item.1
          writeBytes stdout selected
          writeBytes stdout "\n".toUTF8
          stdout.flush
          pure (.ok source)
  | .generate => pure (.error "stdin operation was not selected")

def pushStringField (fields : Array String) (key value : String) : Array String :=
  fields.push (jsonQuote key ++ ":" ++ jsonQuote value)

/-- Continuation metadata carries decimal precision only for textual fractions. -/
def stateNeedsPrecision (options : Options) : Bool :=
  !options.binary &&
    (options.mode == .exponential || options.mode == .logNormal ||
      options.mode == .beta || options.mode == .gamma || options.mode == .weibull ||
      options.mode == .pareto || options.mode == .cauchy || options.mode == .studentT)

theorem binary_state_needs_no_precision (options : Options) (h : options.binary = true) :
    stateNeedsPrecision options = false := by
  simp [stateNeedsPrecision, h]

def canonicalArgs (options : Options) (bounds : Option (Int × Int × Nat)) :
    Except String String := do
  let delimiter ← match String.fromUTF8? options.delimiter with
    | some delimiter => pure delimiter
    | none => throw "delimiter must be valid UTF-8 when continuation metadata is emitted"
  let mut fields : Array String := #[]
  if options.operation != .generate then
    let operation := match options.operation with
      | .choose => "choose"
      | .shuffle => "shuffle"
      | .weighted => "weighted"
      | .generate => "generate"
    fields := pushStringField fields "op" operation
    fields := pushStringField fields "delim" delimiter
    return "{" ++ String.intercalate "," fields.toList ++ "}"
  let some (start, stop, count) := bounds | throw "generation bounds are absent"
  fields := pushStringField fields "distribution" (modeName options.mode)
  let rangeScaled := options.mode.acceptsRange ∧
    !(options.mode == .normal ∧ (options.mean.isSome ∨ options.stddev.isSome))
  if rangeScaled then fields := pushStringField fields "range" s!"{start}..{stop}"
  fields := pushStringField fields "count" (toString count)
  match options.mode with
  | .normal =>
      if !rangeScaled then
        fields := pushStringField fields "mean" (options.mean.map (·.text) |>.getD "0")
        fields := pushStringField fields "stddev" (options.stddev.map (·.text) |>.getD "1")
  | .exponential =>
      fields := pushStringField fields "rate" (options.rate.map (·.text) |>.getD "1")
  | .poisson =>
      fields := pushStringField fields "lambda"
        ((firstSome options.lambda options.mean).map (·.text) |>.getD "1")
  | .geometric =>
      fields := pushStringField fields "p" (options.probability.map (·.text) |>.getD "0.5")
  | .logNormal =>
      fields := pushStringField fields "mean" (options.mean.map (·.text) |>.getD "0")
      fields := pushStringField fields "stddev" (options.stddev.map (·.text) |>.getD "1")
  | .beta =>
      fields := pushStringField fields "alpha" (options.alpha.map (·.text) |>.getD "2")
      fields := pushStringField fields "beta" (options.beta.map (·.text) |>.getD "2")
  | .gamma =>
      fields := pushStringField fields "shape" (options.shape.map (·.text) |>.getD "2")
      fields := pushStringField fields "rate" (options.rate.map (·.text) |>.getD "1")
  | .weibull | .pareto =>
      fields := pushStringField fields "shape" (options.shape.map (·.text) |>.getD "2")
      fields := pushStringField fields "scale" (options.scale.map (·.text) |>.getD "1")
  | .zipf =>
      fields := pushStringField fields "shape" (options.shape.map (·.text) |>.getD "1")
      fields := pushStringField fields "ranks" (toString (options.ranks.getD 1000))
  | .binomial =>
      fields := pushStringField fields "trials" (toString (options.trials.getD 10))
      fields := pushStringField fields "p" (options.probability.map (·.text) |>.getD "0.5")
  | .cauchy =>
      fields := pushStringField fields "location" (options.location.map (·.text) |>.getD "0")
      fields := pushStringField fields "scale" (options.scale.map (·.text) |>.getD "1")
  | .studentT =>
      fields := pushStringField fields "df" (options.shape.map (·.text) |>.getD "5")
      fields := pushStringField fields "scale" (options.scale.map (·.text) |>.getD "1")
  | .uniform | .edgeBiased | .logUniform => pure ()
  if stateNeedsPrecision options then
    fields := pushStringField fields "precision" (toString options.precision)
  if options.binary then fields := fields.push "\"binary\":true"
  let encoding := if options.binary then
      if options.encoding == .base64 then "base64"
      else if options.encoding == .hex then "binary-hex"
      else "raw"
    else if options.encoding == .hex then "hex"
    else "text"
  fields := pushStringField fields "encoding" encoding
  if !options.binary then fields := pushStringField fields "delim" delimiter
  pure ("{" ++ String.intercalate "," fields.toList ++ "}")

def metadata (options : Options) (source : CliSource.Source)
    (bounds : Option (Int × Int × Nat)) (notices : Array String) : Except String (Option String) := do
  let noticeJson := String.intercalate "," (notices.toList.map jsonQuote)
  match CliSource.seed? source, CliSource.position? source with
  | some seed, some position =>
      let args ← canonicalArgs options bounds
      pure (some ("{\"sv\":3,\"rv\":" ++ jsonQuote version ++ ",\"seed\":\"0x" ++ byteHex seed ++
        "\",\"next_pos\":" ++ jsonQuote (toString position) ++
        ",\"args\":" ++ args ++
        ",\"notices\":[" ++ noticeJson ++ "],\"warnings\":[]}\n"))
  | _, _ =>
      if notices.isEmpty then pure none
      else pure (some ("{\"sv\":3,\"rv\":" ++ jsonQuote version ++
        ",\"notices\":[" ++ noticeJson ++ "],\"warnings\":[]}\n"))

def runGeneration (options : Options) : IO (Except String Unit) := do
  if options.stateStdout ∧ options.count.isNone ∧ (options.binary ∨ options.streaming) then
    return .error "streaming with --state-stdout requires --count"
  let sourceResult ← makeSource options
  let .ok (options, source) := sourceResult |
    return .error (match sourceResult with | .error message => message | _ => "source failed")
  if options.operation != .generate then
    let operationResult ← stdinOperation options source
    let .ok source := operationResult |
      return .error (match operationResult with | .error message => message | _ => "stdin operation failed")
    let stateResult := metadata options source none #[]
    let .ok state := stateResult |
      return .error (match stateResult with | .error message => message | _ => "state formatting failed")
    if let some state := state then
      let stream ← if options.stateStdout then IO.getStdout else IO.getStderr
      writeBytes stream state.toUTF8
      stream.flush
    return .ok ()
  let boundsResult := generationBounds options
  let .ok (start, stop, count, showDefault) := boundsResult |
    return .error (match boundsResult with | .error message => message | _ => "bounds failed")
  let result ← if options.binary then emitBinary options source start stop count
    else emitText options source start stop count
  let .ok source := result |
    return .error (match result with | .error message => message | _ => "generation failed")
  let notices := if showDefault then #["with the default range 0..99"] else #[]
  let stateResult := metadata options source (some (start, stop, count)) notices
  let .ok state := stateResult |
    return .error (match stateResult with | .error message => message | _ => "state formatting failed")
  if let some state := state then
    let stream ← if options.stateStdout then IO.getStdout else IO.getStderr
    writeBytes stream state.toUTF8
    stream.flush
  pure (.ok ())

def effectiveArguments (arguments : Array ByteArray) : IO (Array ByteArray) := do
  let some invokedAs := ← IO.getEnv "RANDOML_INVOKED_AS" | return arguments
  if invokedAs.isEmpty then return arguments
  pure (arguments.setIfInBounds 0 invokedAs.toUTF8)

def runTests (executable : String) : IO (Except String Unit) := do
  if (← IO.getEnv "RANDOM_TEST_DEPTH") == some "1" then return .ok ()
  let some path := ← IO.getEnv "RANDOM_TEST_FILE" |
    return .error "could not locate test suite (set RANDOM_TEST_FILE)"
  if path.isEmpty then return .error "could not locate test suite (RANDOM_TEST_FILE is empty)"
  let child ← IO.Process.spawn {
    cmd := path
    env := #[
      ("FAST", some "1"),
      ("RANDOM_TEST_DEPTH", some "0"),
      ("RANDOM_TEST_CLI", some executable),
      ("RANDOM_TEST_CLI_KIND", some "lean")
    ]
  }
  let status ← child.wait
  if status = 0 then pure (.ok ())
  else pure (.error s!"test suite failed with status {status}")

def applyRequestedState (options : Options) : IO (Except String Options) := do
  let some request := options.state | return .ok options
  let fromStdin : Bool := match request with | .stdin => true | .inline _ => false
  if fromStdin ∧ options.operation != .generate then
    return .error "--choose, --shuffle, and --weighted require inline --state JSON"
  let inputResult ← match request with
    | .inline json => pure (.ok json.toUTF8)
    | .stdin => readStateStdin
  let .ok input := inputResult |
    return .error (match inputResult with | .error message => message | _ => "could not read state JSON")
  let appliedResult := State.apply options input
  let .ok applied := appliedResult |
    return .error (match appliedResult with | .error message => message | _ => "state could not be applied")
  if fromStdin ∧ applied.operation != .generate then
    return .error "--choose, --shuffle, and --weighted require inline --state JSON"
  pure (CliOptions.validate applied true)

def run (arguments : Array ByteArray) : IO (Except String Unit) := do
  let arguments ← effectiveArguments arguments
  let program := arguments[0]?.bind String.fromUTF8? |>.map basename |>.getD "randoml"
  let parseResult := CliOptions.parse arguments
  let .ok parsed := parseResult |
    return .error (match parseResult with | .error message => message | _ => "option parsing failed")
  if let some action := parsed.action then
    match action with
    | .about =>
        printAbout program
        return .ok ()
    | .help => return ← printHelp arguments program
    | .test =>
        let executable := arguments[0]?.bind String.fromUTF8? |>.getD program
        return ← runTests executable
  let stateResult ← applyRequestedState parsed
  let .ok stateOptions := stateResult |
    return .error (match stateResult with | .error message => message | _ => "state failed")
  let environmentResult ← updateEnvironmentSeed stateOptions
  let .ok options := environmentResult |
    return .error (match environmentResult with | .error message => message | _ => "environment failed")
  if options.view then
    return ← printChart arguments
      (chartSpec options.mode options.mean options.stddev options.rate options.lambda
        options.alpha options.beta options.shape options.scale options.probability options.location
        options.ranks options.trials options.range false) false
  runGeneration options

@[export randoml_cli_run]
def runRaw (arguments : Array ByteArray) : IO UInt32 := do
  try
    match ← run arguments with
    | .ok () =>
        -- Small help/about/chart writes can remain buffered. Flush before
        -- reporting success so a full or closed destination is observed.
        (← IO.getStdout).flush
        pure (0 : UInt32)
    | .error message =>
        writeBytes (← IO.getStderr) (errorJson message).toUTF8
        pure (1 : UInt32)
  catch error =>
    -- EPIPE is 32 on the supported POSIX/Windows CRTs. Other vanished
    -- resources remain errors; a closed consumer must not emit replay state.
    if let .resourceVanished code _ := error then
      if code == 32 then return (0 : UInt32)
    writeBytes (← IO.getStderr) (errorJson error.toString).toUTF8
    pure (1 : UInt32)

end Randoml.Cli
