import Randoml.Distribution

namespace Randoml.StudentT

open Randoml Fixed

def ParametersValid (degrees scale location : Value) : Prop :=
  Valid degrees ∧ Valid scale ∧ Valid location ∧ degrees.m > 0 ∧ scale.m > 0 ∧
  exponentIn degrees 0 20 = true ∧ exponentIn scale (-20) 20 = true ∧
  exponentIn location (-1000000) 20 = true

instance (degrees scale location : Value) : Decidable (ParametersValid degrees scale location) := by
  unfold ParametersValid
  infer_instance

/-- The normal draw precedes the unit-rate Gamma for both seeded and OS sources. -/
def sampleWith [Monad m] (normal : α → m (Value × α))
    (gamma : α → Value → m (Value × α)) (degrees scale location : Value) (source : α) :
    m (Option (Value × α)) := do
  if !decide (ParametersValid degrees scale location) then return none
  let (z, source) ← normal source
  let shape := { degrees with e := degrees.e - 1 }
  let (unitGamma, source) ← gamma source shape
  if unitGamma.m ≤ 0 then return none
  let some denominator := sqrt? (div unitGamma shape) | return none
  pure (some (add location (mul scale (div z denominator)), source))

def sample (state : Drbg) (degrees scale location : Value) : Option (Value × Drbg) := do
  let normal (state : Drbg) : Option (Value × Drbg) := do
    let parameters ← NormalParameters.create Value.zero (fromInt 1)
    let (value, next) ← Randoml.normal state parameters
    pure (value.value, next)
  let gamma (state : Drbg) (shape : Value) : Option (Value × Drbg) := do
    let parameters ← GammaParameters.create shape (fromInt 1)
    let (value, next) ← Randoml.gamma state parameters
    pure (value.value, next)
  let result ← sampleWith normal gamma degrees scale location state
  result

def cauchy (state : Drbg) (location scale : Value) : Option (Value × Drbg) :=
  sample state (fromInt 1) scale location

end Randoml.StudentT
