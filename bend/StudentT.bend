import Base
import ./Core.bend as Core
import ./Fixed.bend as Fixed
import ./Draw.bend as Draw
import ./Sampler.bend as Sampler
import ./Ziggurat.bend as Ziggurat

def variate(+shape: Fixed.Fixed, scale: Fixed.Fixed, location: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	do Draw.Program<Fixed.Fixed>:
		z : Fixed.Fixed <- Ziggurat.normal()
		+g : Fixed.Fixed <- Sampler.gamma(shape)
		Sampler.guard(Fixed.Fixed, Core.choose_word(Fixed.less(Fixed.zero(), g), 0, 5), u => (
			do Draw.Program<Fixed.Fixed>:
				ratio : Fixed.Fixed <- Sampler.arithmetic(Fixed.div(g, shape))
				denominator : Fixed.Fixed <- Sampler.arithmetic(Fixed.sqrt(ratio))
				t : Fixed.Fixed <- Sampler.arithmetic(Fixed.div(z, denominator))
				scaled : Fixed.Fixed <- Sampler.arithmetic(Fixed.mul(scale, t))
				Sampler.arithmetic(Fixed.add(location, scaled))
		))

def reduce(degrees: Fixed.Fixed, scale: Fixed.Fixed, location: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	match degrees:
		case Fixed.Fixed{m, e}:
			variate(Fixed.Fixed{m, (e - 1 : U32)}, scale, location)

def sample(+degrees: Fixed.Fixed, +scale: Fixed.Fixed, +location: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	Sampler.guard(Fixed.Fixed, Sampler.parameter(degrees, 0, 20, True{}), u =>
		Sampler.guard(Fixed.Fixed, Sampler.parameter(scale, 4294967276, 20, True{}), u =>
			Sampler.guard(Fixed.Fixed, Sampler.parameter(location, 4293967296, 20, False{}), u =>
				reduce(degrees, scale, location))))
