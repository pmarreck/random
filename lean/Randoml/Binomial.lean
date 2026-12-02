import Randoml.Distribution

namespace Randoml.Binomial

open Randoml Fixed

def maxTrials : Nat := 2097152

private def bernoulliLoop [Monad m] (word : α → m (UInt32 × α)) :
    Nat → Value → α → m (Option (Bool × α))
  | 0, _, _ => pure none
  | fuel + 1, p, source => do
      let scaled := { p with e := p.e + 32 }
      let digit := toIntTrunc scaled
      let (draw, source) ← word source
      if Int.ofNat draw.toNat != digit then
        return some (Int.ofNat draw.toNat < digit, source)
      let residual := sub scaled (fromInt digit)
      if residual.m == 0 then pure (some (false, source))
      else bernoulliLoop word fuel residual source

private def direct [Monad m] (word : α → m (UInt32 × α)) (p : Value) :
    Nat → Nat → α → m (Option (Nat × α))
  | 0, total, source => pure (some (total, source))
  | fuel + 1, total, source => do
      -- Every equal 32-bit digit shifts the unresolved suffix by 32 bits.
      let some (success, source) ← bernoulliLoop word (((-p.e).toNat + 62) / 32 + 1) p source |
        return none
      direct word p fuel (if success then total + 1 else total) source

private def split [Monad m] (word : α → m (UInt32 × α))
    (beta : α → Value → Value → m (Value × α)) :
    Nat → Nat → Value → Nat → α → m (Option (Nat × α))
  | 0, _, _, _, _ => pure none
  | fuel + 1, n, p, total, source => do
      let one := fromInt 1
      if n == 0 || p.m == 0 then return some (total, source)
      if compare p one == 0 then return some (total + n, source)
      if n ≤ 24 then return ← direct word p n total source
      let a := n / 2 + 1
      let b := n + 1 - a
      let (pivot, source) ← beta source (fromInt (Int.ofNat a)) (fromInt (Int.ofNat b))
      if compare p pivot < 0 then
        split word beta fuel (a - 1) (div p pivot) total source
      else
        split word beta fuel (b - 1) (div (sub p pivot) (sub one pivot)) (total + a) source

def sampleWith [Monad m] (word : α → m (UInt32 × α))
    (beta : α → Value → Value → m (Value × α)) (trials : Nat) (p : Value) (source : α) :
    m (Option (Nat × α)) :=
  if Valid p ∧ trials ≤ maxTrials ∧ p.m ≥ 0 ∧ p.e ≥ -1000000 ∧ compare p (fromInt 1) ≤ 0 then
    split word beta 22 trials p 0 source
  else pure none

def sample (state : Drbg) (trials : Nat) (p : Value) : Option (Nat × Drbg) := do
  let draw : Drbg → Value → Value → Option (Value × Drbg) := fun source a b => do
    let parameters ← BetaParameters.create a b
    let (value, next) ← Randoml.beta source parameters
    pure (value.value, next)
  let word := fun current : Drbg => do
    let (bytes, next) ← current.fill 4
    pure (u32be bytes, next)
  let result ← sampleWith word draw trials p state
  result

end Randoml.Binomial
