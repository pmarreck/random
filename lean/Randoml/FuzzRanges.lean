import Randoml.Fixed

namespace Randoml.FuzzRanges
open Randoml.Fixed

def validBounds (lo hi : Int) : Bool :=
  decide (lo ≥ -clamp ∧ hi ≤ clamp ∧ lo ≤ hi ∧ hi - lo < clamp)

private def addAnchor (lo hi : Int) (values : Array Int) (point : Int) : Array Int :=
  if point < lo ∨ point > hi ∨ values.back? == some point then values else values.push point

def anchors (lo hi : Int) : Option (Array Int) := do
  if !validBounds lo hi then none else pure ()
  let add := addAnchor lo hi
  let mut values := add #[] lo
  for i in [:51] do
    let center := -(Int.ofNat (2 ^ (53 - i)))
    values := add (add (add values (center - 1)) center) (center + 1)
  for i in [:11] do values := add values (Int.ofNat i - 5)
  for i in [3:54] do
    let center := Int.ofNat (2 ^ i)
    values := add (add (add values (center - 1)) center) (center + 1)
  return add values hi

def edgeWith [Monad m] (draw : σ → Int → Int → m (Int × σ)) (state : σ)
    (lo hi : Int) (points : Array Int) : m (Int × σ) := do
  if lo == hi then return (lo, state)
  let (branch, state) ← draw state 0 1
  if branch != 0 then draw state lo hi else do
    let (index, state) ← draw state 1 (Int.ofNat points.size)
    return (points[(index - 1).toNat]?.getD lo, state)

def logarithmicWith [Monad m] (draw : σ → Int → Int → m (Int × σ))
    (lo hi : Int) : Nat → σ → m (Option (Int × σ))
  | 0, _ => pure none
  | fuel + 1, state => do
    if lo == hi then return some (lo, state)
    let first := (fromInt lo).e
    let last := (fromInt hi).e
    if last - first ≤ 1 then
      let (value, state) ← draw state lo hi
      let (threshold, state) ← draw state 1 value
      if threshold ≤ lo then return some (value, state)
      logarithmicWith draw lo hi fuel state
    else
      let (exponent, state) ← draw state first last
      let base := Int.ofNat (2 ^ exponent.toNat)
      let (offset, state) ← draw state 0 (base - 1)
      if offset < lo - base ∨ offset > hi - base then
        logarithmicWith draw lo hi fuel state
      else
        let value := base + offset
        let (threshold, state) ← draw state 1 value
        if threshold ≤ base then return some (value, state)
        logarithmicWith draw lo hi fuel state

end Randoml.FuzzRanges
