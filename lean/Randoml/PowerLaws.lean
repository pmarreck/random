import Randoml.Distribution

namespace Randoml

open Fixed

structure ParetoParameters where
  shape : Positive
  scale : Positive
  shapeExponent : 0 ≤ shape.value.e ∧ shape.value.e ≤ 20
  scaleExponent : (-20 : Int) ≤ scale.value.e ∧ scale.value.e ≤ 20

def ParetoParameters.create (shape scale : Value) : Option ParetoParameters := do
  let shape ← Positive.ofValue? shape
  let scale ← Positive.ofValue? scale
  if hs : 0 ≤ shape.value.e ∧ shape.value.e ≤ 20 then
    if ht : (-20 : Int) ≤ scale.value.e ∧ scale.value.e ≤ 20 then
      some { shape, scale, shapeExponent := hs, scaleExponent := ht }
    else none
  else none

def paretoFromUniform (parameters : ParetoParameters) (u : Value) : Option Canonical := do
  let one := fromInt 1
  if u.m ≤ 0 ∨ compare u one ≥ 0 then none else pure ()
  if compare parameters.shape.value one == 0 then
    Canonical.ofValue? (div parameters.scale.value u)
  else
    let logarithm ← ln? u
    let factor ← exp? (div (neg logarithm) parameters.shape.value)
    Canonical.ofValue? (mul parameters.scale.value factor)

def pareto (state : Drbg) (parameters : ParetoParameters) : Option (Canonical × Drbg) := do
  let (u, state) ← nonzeroUniform state
  let value ← paretoFromUniform parameters u.value
  pure (value, state)

/-- Prepared finite Zipf on 1..ranks, using masses of dyadic blocks. -/
structure Zipf where
  private mk ::
  shape : Positive
  ranks : Nat
  ends : Array Int
  total : Int

def Zipf.prepare (shape : Value) (ranks : Nat) : Option Zipf := do
  let shape ← Positive.ofValue? shape
  if ranks < 1 ∨ ranks > 1048576 ∨ shape.value.e < -3 ∨
      compare shape.value (fromInt 2) > 0 then none else pure ()
  let last := Nat.log2 ranks
  let slope := sub (fromInt 1) shape.value
  let anchor : Int := if slope.m > 0 then Int.ofNat last else 0
  let logSlope := mul slope ln2
  let mut ends := #[]
  let mut total := 0
  for index in [:last + 1] do
    let exponent := mul logSlope (fromInt (Int.ofNat index - anchor))
    let mass ← exp? exponent
    total := total + toIntTrunc { mass with e := mass.e + 48 }
    ends := ends.push total
  pure {shape, ranks, ends, total}

def Zipf.blockStart (plan : Zipf) (ticket : Int) : Option Int := do
  for index in [:plan.ends.size] do
    if ticket < plan.ends[index]! then
      return Int.ofNat (2 ^ index)
  none

def Zipf.probability (plan : Zipf) (start rank : Int) : Option Value := do
  if start < 1 ∨ rank < start ∨ rank > Int.ofNat plan.ranks then none else pure ()
  let ratio := div (fromInt start) (fromInt rank)
  if compare plan.shape.value (fromInt 1) == 0 then some ratio
  else pow? ratio plan.shape.value

private def zipfLoop [Monad m] (range : α → Int → Int → m (Int × α))
    (draw : α → m (Value × α)) : Nat → α → Zipf → m (Option (Int × α))
  | 0, _, _ => pure none
  | fuel + 1, state, plan => do
      let (ticket, state) ← range state 0 (plan.total - 1)
      let some start := plan.blockStart ticket | return none
      let (rank, state) ← if start == 1 then pure (1, state)
        else range state start (start + start - 1)
      if rank > Int.ofNat plan.ranks then
        zipfLoop range draw fuel state plan
      else if rank == start then
        pure (some (rank, state))
      else
        let some p := plan.probability start rank | return none
        let (u, state) ← draw state
        if compare u p < 0 then pure (some (rank, state))
        else zipfLoop range draw fuel state plan

def Zipf.sampleWith [Monad m] (plan : Zipf) (range : α → Int → Int → m (Int × α))
    (draw : α → m (Value × α)) (fuel : Nat) (state : α) : m (Option (Int × α)) :=
  if plan.ranks == 1 then pure (some (1, state)) else zipfLoop range draw fuel state plan

def Zipf.sample (plan : Zipf) (state : Drbg) : Option (Int × Drbg) := do
  let draw := fun current => do
    let (value, next) ← uniform current
    pure (value.value, next)
  let outcome ← plan.sampleWith Drbg.range draw ((maxExactPosition - state.position) / 8 + 1) state
  outcome

end Randoml
