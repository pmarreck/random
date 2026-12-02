import Fixed
import Draw
import Sampler

StudentT :: [].{
	sample : Fixed, Fixed, Fixed -> Draw(Fixed)
	sample = |degrees, scale, location| {
		(dm, de) = degrees.parts()
		(sm, se) = scale.parts()
		(_, le) = location.parts()
		if !degrees.is_valid() or !scale.is_valid() or !location.is_valid() or dm <= 0 or sm <= 0 {
			Draw.fail(Invalid)
		} else if de < 0 or de > 20 or se < -20 or se > 20 or le < -1000000 or le > 20 {
			Draw.fail(Numeric)
		} else {
			Draw.from_try(Fixed.from_parts(dm, de - 1)).and_then(|shape|
				Sampler.normal(Fixed.zero, Fixed.from_int(1)).and_then(|z|
					Sampler.gamma(shape).and_then(|g| Draw.from_try(scaled_value(g, z, shape, scale, location)))))
		}
	}
}

scaled_value : Fixed, Fixed, Fixed, Fixed, Fixed -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
scaled_value = |gamma, z, shape, scale, location| {
	if gamma.parts().0 <= 0 return Err(Numeric)
	denominator = gamma.div(shape)?.sqrt()?
	location.add(scale.mul(z.div(denominator)?)?)
}
