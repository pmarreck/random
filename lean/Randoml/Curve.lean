import Randoml.Distribution
import Randoml.Geometric
import Randoml.Binomial
import Randoml.StudentT
import Randoml.FuzzRanges

namespace Randoml.Curve

open Randoml.Fixed

def maxSamples : Nat := 4096
def heightMaximum : Int := 65535

inductive Kind
  | normal
  | exponential
  | poisson
  | geometric
  | logNormal
  | beta
  | gamma
  | weibull
  | pareto
  | zipf
  | binomial
  | cauchy
  | studentT
  | edgeBiased
  | logUniform
deriving BEq, Repr

structure Samples where
  heights : Array UInt16
  xMin : Value
  xMax : Value
deriving BEq, Repr

private def fraction (index denominator : Nat) : Value :=
  div (fromInt (Int.ofNat index)) (fromInt (Int.ofNat denominator))

def height (relative : Value) : UInt16 :=
  if relative.m ≤ 0 then
    0
  else if compare relative (fromInt 1) ≥ 0 then
    UInt16.ofNat 65535
  else
    UInt16.ofNat (toIntTrunc (mul relative (fromInt heightMaximum))).toNat

private def fuzz (isEdge : Bool) (first second : Value) (capacity : Nat) : Option Samples := do
  let lo := toIntTrunc first
  let hi := toIntTrunc second
  if compare first (fromInt lo) != 0 ∨ compare second (fromInt hi) != 0 ∨
    !FuzzRanges.validBounds lo hi ∨ (!isEdge ∧ lo < 1) then none else pure ()
  let count := min capacity (hi - lo + 1).toNat
  if count == 1 then return { heights := #[65535], xMin := first, xMax := second }
  let denominator := Int.ofNat (count - 1)
  let span := hi - lo
  let offset := fun (i : Nat) => Int.ofNat i * (span / denominator) +
    (Int.ofNat i * (span % denominator) + denominator / 2) / denominator
  let heights ← if isEdge then do
    let points ← FuzzRanges.anchors lo hi
    let anchorCount := Int.ofNat points.size
    let baseline := height (div (fromInt anchorCount) (fromInt (span + 1 + anchorCount)))
    let mut heights := Array.replicate count baseline
    let mut index := 0
    for point in points do
      for _ in [index:count - 1] do
        let left := offset index
        if 2 * (point - lo - left) ≤ offset (index + 1) - left then break
        index := index + 1
      heights := heights.set! index 65535
    pure heights
  else pure <| (List.range count).toArray.map fun index =>
    height (div first (fromInt (lo + offset index)))
  return { heights, xMin := first, xMax := second }

private def relative (score maximum : Value) : Option Value := do
  let difference := sub score maximum
  if difference.m ≥ 0 then
    pure (fromInt 1)
  else if compare difference (fromInt (-64)) < 0 then
    pure Value.zero
  else
    exp? difference

private def maximum? : List Value → Option Value
  | [] => none
  | first :: rest =>
      some (rest.foldl (fun maximum value =>
        if compare value maximum > 0 then value else maximum) first)

private def normal (mean stddev : Value) (count : Nat) : Option Samples := do
  if stddev.m ≤ 0 ∨ !exponentIn stddev (-1000000) 1000000 ∨
      !exponentIn mean (-1000000) 1000000 then none else pure ()
  let four := fromInt 4
  let eight := fromInt 8
  let two := fromInt 2
  let spread := mul four stddev
  let heights ← (List.range count).mapM fun index => do
    let z := sub (mul eight (fraction index (count - 1))) four
    let score := neg (div (mul z z) two)
    let value ← exp? score
    pure (height value)
  pure {
    heights := heights.toArray
    xMin := sub mean spread
    xMax := add mean spread
  }

private def exponential (rate : Value) (count : Nat) : Option Samples := do
  if rate.m ≤ 0 ∨ !exponentIn rate (-1000000) 1000000 then none else pure ()
  let six := fromInt 6
  let heights ← (List.range count).mapM fun index => do
    let score := neg (mul six (fraction index (count - 1)))
    let value ← exp? score
    pure (height value)
  pure {
    heights := heights.toArray
    xMin := Value.zero
    xMax := div six rate
  }

private def poissonInitial (lambda : Value) (current minimum : Int) : Value :=
  (List.range (current - minimum).toNat).foldl (fun probability offset =>
    let divisor := fromInt (current - Int.ofNat offset)
    mul probability (div divisor lambda)) (fromInt 1)

private def poissonStep (lambda : Value) (state : Int × Value) (target : Int) : Int × Value :=
  (List.range (target - state.1).toNat).foldl (fun state _ =>
    let current := state.1 + 1
    (current, mul state.2 (div lambda (fromInt current)))) state

private def poisson (lambda : Value) (capacity : Nat) : Option Samples := do
  if lambda.m ≤ 0 ∨ !exponentIn lambda (-1000000) 19 then none else pure ()
  let mode := toIntTrunc lambda
  let root ← sqrt? lambda
  let radius := toIntTrunc (mul (fromInt 6) root) + 1
  let minimum := max 0 (mode - radius)
  let maximum := mode + radius
  let integerCount := (maximum - minimum + 1).toNat
  let count := min integerCount capacity
  if count < 2 then none else pure ()
  let probability := poissonInitial lambda mode minimum
  let span := (maximum - minimum).toNat
  let denominator := count - 1
  let result := (List.range count).foldl (fun state index =>
    let numerator := index * span + denominator / 2
    let target := minimum + Int.ofNat (numerator / denominator)
    let next := poissonStep lambda state.1 target
    (next, state.2.push (height next.2))) ((minimum, probability), #[])
  pure {
    heights := result.2
    xMin := fromInt minimum
    xMax := fromInt maximum
  }

private def logNormalScore (sigmaSquared xMaxScaled : Value)
    (index denominator : Nat) : Option Value := do
  let x := mul xMaxScaled (fraction index denominator)
  let logarithm ← ln? x
  let shifted := add logarithm sigmaSquared
  pure (neg (div (mul shifted shifted) (mul (fromInt 2) sigmaSquared)))

private def geometric (p : Value) (count : Nat) : Option Samples := do
  let _ ← Geometric.Probability.create p
  let one := fromInt 1
  let maximum := div (fromInt 6) p
  let logSurvival ← if compare p one = 0 then some Value.zero else
    if p.e < -4 then
      -- Eight log1p terms avoid cancellation. For p<1/16 and x<=6/p,
      -- the omitted exponent is <6*p^8/(9*(1-p)) <1.66e-10.
      let result := (List.range 7).foldl (fun state offset =>
        let power := mul state.1 p
        (power, add state.2 (div power (fromInt (Int.ofNat (offset + 2)))))) (p,p)
      some (neg result.2)
    else ln? (sub one p)
  let heights ← (List.range count).mapM fun index => do
    let x := mul maximum (fraction index (count - 1))
    let k := if x.e < 0 then Value.zero else if x.e < 62 then
      fromInt (x.m / Int.ofNat (2 ^ (62 - x.e).toNat)) else x
    if compare p one = 0 then pure (if k.m = 0 then UInt16.ofNat 65535 else 0) else do
      let relative ← exp? (mul logSurvival k)
      pure (height relative)
  pure { heights := heights.toArray, xMin := Value.zero, xMax := maximum }

private def logNormal (mean stddev : Value) (count : Nat) : Option Samples := do
  if stddev.m ≤ 0 ∨ !exponentIn stddev (-1000000) 23 ∨
      !exponentIn mean (-1000000) 27 then none else pure ()
  let spanUnbounded := div (mul stddev (fromInt 13)) (fromInt 8)
  let twenty := fromInt 20
  let span := if compare spanUnbounded twenty < 0 then spanUnbounded else twenty
  let xMaxScaled ← exp? span
  let sigmaSquared := mul stddev stddev
  let scores ← (List.range (count - 1)).mapM fun offset =>
    logNormalScore sigmaSquared xMaxScaled (offset + 1) (count - 1)
  let maximum ← maximum? scores
  let heights ← scores.mapM fun score => do
    let value ← relative score maximum
    pure (height value)
  let endpoint ← exp? (add mean span)
  pure {
    heights := (#[0] ++ heights.toArray)
    xMin := Value.zero
    xMax := endpoint
  }

private def betaScore (alphaMinusOne betaMinusOne : Value)
    (index count : Nat) : Option Value := do
  let numerator := fromInt (Int.ofNat (index * 2 + 1))
  let denominator := fromInt (Int.ofNat (count * 2))
  let x := div numerator denominator
  let oneMinusX := sub (fromInt 1) x
  let first ← ln? x
  let second ← ln? oneMinusX
  pure (add (mul alphaMinusOne first) (mul betaMinusOne second))

private def beta (alpha beta : Value) (count : Nat) : Option Samples := do
  if alpha.m ≤ 0 ∨ beta.m ≤ 0 ∨ !exponentIn alpha (-20) 20 ∨
      !exponentIn beta (-20) 20 then none else pure ()
  let alphaMinusOne := sub alpha (fromInt 1)
  let betaMinusOne := sub beta (fromInt 1)
  let scores ← (List.range count).mapM fun index =>
    betaScore alphaMinusOne betaMinusOne index count
  let maximum ← maximum? scores
  let heights ← scores.mapM fun score => do
    let value ← relative score maximum
    pure (height value)
  pure {
    heights := heights.toArray
    xMin := Value.zero
    xMax := fromInt 1
  }

private def gamma (shape rate : Value) (count : Nat) : Option Samples := do
  if shape.m ≤ 0 ∨ rate.m ≤ 0 ∨ !exponentIn shape (-20) 20 ∨
      !exponentIn rate (-20) 20 then none else pure ()
  let root ← sqrt? shape
  let spread := mul (fromInt 6) root
  let start := sub shape spread
  let minimum := if start.m < 0 then Value.zero else start
  let maximum := add shape spread
  let span := sub maximum minimum
  let power := sub shape (fromInt 1)
  let denominator := fromInt (Int.ofNat (count * 2))
  let scores ← (List.range count).mapM fun i => do
    let fraction := div (fromInt (Int.ofNat (2 * i + 1))) denominator
    let t := add minimum (mul span fraction)
    let log ← ln? t
    pure (sub (mul power log) t)
  let peak ← maximum? scores
  let heights ← scores.mapM fun score => do
    let value ← relative score peak
    pure (height value)
  pure { heights := heights.toArray, xMin := div minimum rate, xMax := div maximum rate }

private def weibull (shape scale : Value) (count : Nat) : Option Samples := do
  if shape.m ≤ 0 ∨ scale.m ≤ 0 ∨ !exponentIn shape (-3) 20 ∨
      !exponentIn scale (-20) 20 then none else pure ()
  let one := fromInt 1
  let (minimum, maximum) := if compare shape one < 0 then (Value.zero, fromInt 4)
    else
      let spread := div (fromInt 6) shape
      let start := sub one spread
      (if start.m < 0 then Value.zero else start, add one spread)
  let span := sub maximum minimum
  let power := sub shape one
  let denominator := fromInt (Int.ofNat (count * 2))
  let scores ← (List.range count).mapM fun i => do
    let fraction := div (fromInt (Int.ofNat (2 * i + 1))) denominator
    let log ← ln? (add minimum (mul span fraction))
    let falloff ← exp? (mul shape log)
    pure (sub (mul power log) falloff)
  let peak ← maximum? scores
  let heights ← scores.mapM fun score => do
    let value ← relative score peak
    pure (height value)
  pure { heights := heights.toArray, xMin := mul minimum scale, xMax := mul maximum scale }

private def pareto (shape scale : Value) (count : Nat) : Option Samples := do
  if shape.m ≤ 0 ∨ scale.m ≤ 0 ∨ !exponentIn shape 0 20 ∨
      !exponentIn scale (-20) 20 then none else pure ()
  let one := fromInt 1
  let logarithm ← ln? (fromInt 100)
  let endRatio ← exp? (div logarithm shape)
  let spread := sub endRatio one
  let power := add shape one
  let heights ← (List.range count).mapM fun i => do
    let ratio := add one (mul spread (fraction i (count - 1)))
    let value ← ln? ratio
    pure (height (← exp? (neg (mul power value))))
  pure { heights := heights.toArray, xMin := scale, xMax := mul scale endRatio }

private def zipf (shape ranks : Value) (capacity : Nat) : Option Samples := do
  let n := (toIntTrunc ranks).toNat
  if shape.m ≤ 0 ∨ shape.e < -3 ∨ compare shape (fromInt 2) > 0 ∨
      n < 1 ∨ n > 1048576 ∨ compare ranks (fromInt (Int.ofNat n)) != 0 then none else pure ()
  let count := min n capacity
  let heights ← if count == 1 then pure #[65535] else do
    let denominator := count - 1
    let values ← (List.range count).mapM fun i => do
      let rank := 1 + (i * (n - 1) + denominator / 2) / denominator
      let log ← ln? (fromInt (Int.ofNat rank))
      pure (height (← exp? (neg (mul shape log))))
    pure values.toArray
  pure { heights, xMin := fromInt 1, xMax := ranks }

private def binomial (trials p : Value) (capacity : Nat) : Option Samples := do
  let n := toIntTrunc trials
  let one := fromInt 1
  if n < 0 ∨ n.toNat > Randoml.Binomial.maxTrials ∨ compare trials (fromInt n) != 0 ∨
     p.m < 0 ∨ compare p one > 0 ∨ !exponentIn p (-1000000) 0 then return ← none
  if n == 0 ∨ p.m == 0 ∨ compare p one == 0 then
    let x := if compare p one == 0 then trials else Value.zero
    return { heights := #[65535], xMin := x, xMax := x }
  let q := sub one p
  let mode := min n (toIntTrunc (mul (fromInt (n+1)) p))
  let root ← sqrt? (mul (mul trials p) q)
  let radius := toIntTrunc (mul (fromInt 6) root) + 1
  let minimum := max 0 (mode - radius)
  let maximum := min n (mode + radius)
  let count := min capacity (maximum - minimum + 1).toNat
  let odds := div p q
  let initial := (List.range (mode - minimum).toNat).foldl (fun probability i =>
    let current := mode - Int.ofNat i
    mul probability (div (fromInt current) (mul (fromInt (n - current + 1)) odds))) one
  let denominator := count - 1
  let (_, _, heights) := (List.range count).foldl (fun (current, probability, heights) i =>
    let target := minimum + Int.ofNat ((i * (maximum - minimum).toNat + denominator / 2) / denominator)
    let next := (List.range (target - current).toNat).foldl (fun probability offset =>
      let k := current + Int.ofNat offset + 1
      if k == mode then one
      else mul probability (div (mul (fromInt (n - k + 1)) odds) (fromInt k))) probability
    (target, next, heights.push (height next))) (minimum, initial, #[])
  pure { heights, xMin := fromInt minimum, xMax := fromInt maximum }

private def studentT (degrees scale location : Value) (count : Nat) : Option Samples := do
  if !decide (StudentT.ParametersValid degrees scale location) then return ← none
  let one := fromInt 1
  let six := fromInt 6
  let radius := add six (div six degrees)
  let power := neg (div (add degrees one) (fromInt 2))
  let last := Int.ofNat (count-1)
  let heights ← (List.range count).mapM fun i => do
    let t := mul radius (div (fromInt (Int.ofNat (2*i) - last)) (fromInt last))
    let logarithm ← ln? (add one (div (mul t t) degrees))
    pure (height (← exp? (mul power logarithm)))
  let spread := mul radius scale
  pure { heights := heights.toArray, xMin := sub location spread, xMax := add location spread }

def sample (kind : Kind) (first second : Value) (count : Nat) : Option Samples := do
  if count < 2 ∨ maxSamples < count then none else pure ()
  match kind with
  | .normal => normal first second count
  | .exponential =>
      if second.m != 0 then none else exponential first count
  | .poisson =>
      if second.m != 0 then none else poisson first count
  | .geometric =>
      if second.m != 0 then none else geometric first count
  | .logNormal => logNormal first second count
  | .beta => beta first second count
  | .gamma => gamma first second count
  | .weibull => weibull first second count
  | .pareto => pareto first second count
  | .zipf => zipf first second count
  | .binomial => binomial first second count
  | .cauchy => studentT (fromInt 1) second first count
  | .studentT => studentT first second Value.zero count
  | .edgeBiased => fuzz true first second count
  | .logUniform => fuzz false first second count

end Randoml.Curve
