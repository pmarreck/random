import Fixed
import Geometric
import FuzzRanges

# Canonical chart geometry: integer relative heights, exact axis bounds and
# a stem-rendering hint. Terminal, pixels and encodings live elsewhere.
Chart :: { heights : List(U16), x_min : Fixed, x_max : Fixed, discrete : Bool }.{
	Kind := [Normal, Exponential, Poisson, Geometric, LogNormal, Beta, Gamma, Weibull, Pareto, Zipf, Binomial, Cauchy, StudentT, EdgeBiased, LogUniform]

	heights : Chart -> List(U16)
	heights = |model| model.heights

	bounds : Chart -> (Fixed, Fixed)
	bounds = |model| (model.x_min, model.x_max)

	discrete : Chart -> Bool
	# True for uncompressed Poisson stems, not a classification of the law;
	# the shared view draws geometric and compressed Poisson samples as lines.
	discrete = |model| model.discrete

	is_eq : Chart, Chart -> Bool
	is_eq = |a, b| a.heights == b.heights and a.x_min.is_eq(b.x_min) and
		a.x_max.is_eq(b.x_max) and a.discrete == b.discrete

	sample : Kind, Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
	sample = |kind, first, second, capacity| {
		if !first.is_valid() or !second.is_valid() or capacity < 2 or capacity > 4096 {
			return Err(Invalid)
		}
		match kind {
			Normal => {
				if second.parts().0 <= 0 return Err(Invalid)
				check_parameter(first, -1000000, 1000000, Bool.False)?
				check_parameter(second, -1000000, 1000000, Bool.True)?
				normal(first, second, capacity)
			}
			Exponential => {
				if !second.is_zero() return Err(Invalid)
				check_parameter(first, -1000000, 1000000, Bool.True)?
				exponential(first, capacity)
			}
			Poisson => {
				if !second.is_zero() return Err(Invalid)
				check_parameter(first, -1000000, 19, Bool.True)?
				poisson(first, capacity)
			}
			Geometric => {
				if !second.is_zero() return Err(Invalid)
				_ = Geometric.new(first)?
				geometric(first, capacity)
			}
			LogNormal => {
				if second.parts().0 <= 0 return Err(Invalid)
				check_parameter(first, -1000000, 27, Bool.False)?
				check_parameter(second, -1000000, 23, Bool.True)?
				log_normal(first, second, capacity)
			}
			Beta => {
				if first.parts().0 <= 0 or second.parts().0 <= 0 return Err(Invalid)
				check_parameter(first, -20, 20, Bool.True)?
				check_parameter(second, -20, 20, Bool.True)?
				beta(first, second, capacity)
			}
			Gamma => {
				if first.parts().0 <= 0 or second.parts().0 <= 0 return Err(Invalid)
				check_parameter(first, -20, 20, Bool.True)?
				check_parameter(second, -20, 20, Bool.True)?
				gamma(first, second, capacity)
			}
			Weibull => {
				check_parameter(first, -3, 20, Bool.True)?
				check_parameter(second, -20, 20, Bool.True)?
				weibull(first, second, capacity)
			}
			Pareto => {
				check_parameter(first, 0, 20, Bool.True)?
				check_parameter(second, -20, 20, Bool.True)?
				pareto(first, second, capacity)
			}
			Zipf => zipf(first, second, capacity)
			Binomial => binomial(first, second, capacity)
			Cauchy => student_t(one, second, first, capacity)
			StudentT => student_t(first, second, Fixed.zero, capacity)
			EdgeBiased => fuzz(first, second, capacity, Bool.True)
			LogUniform => fuzz(first, second, capacity, Bool.False)
		}
	}
}

fuzz_offset : I64, I64, I64 -> I64
fuzz_offset = |index, denominator, span| index * span.div_trunc_by(denominator) +
	(index * span.rem_by(denominator) + denominator.div_trunc_by(2)).div_trunc_by(denominator)

fuzz : Fixed, Fixed, U64, Bool -> Try(Chart, [Invalid, Numeric, DivisionByZero])
fuzz = |lo_value, hi_value, capacity, edge| {
	lo = lo_value.to_int_trunc()
	hi = hi_value.to_int_trunc()
	if !lo_value.is_eq(Fixed.from_int(lo)) or !hi_value.is_eq(Fixed.from_int(hi)) or
		!FuzzRanges.valid(lo, hi) or (!edge and lo < 1) return Err(Invalid)
	span = hi - lo
	length = (span + 1).to_u64_wrap()
	count = if length <= capacity length else capacity
	if count == 1 return Ok({ heights: [65535], x_min: lo_value, x_max: hi_value, discrete: Bool.True })
	denominator = (count - 1).to_i64_wrap()
	var $heights = []
	if edge {
		points = FuzzRanges.anchors(lo, hi)?
		n = points.len().to_i64_wrap()
		base = height(Fixed.from_int(n).div(Fixed.from_int(span + 1 + n))?)?
		$heights = List.repeat(base, count)
		var $index = 0.U64
		for point in points {
			while $index + 1 < count {
				column = $index.to_i64_wrap()
				left = fuzz_offset(column, denominator, span)
				right = fuzz_offset(column + 1, denominator, span)
				if 2 * (point - lo - left) <= right - left break
				$index = $index + 1
			}
			$heights = match $heights.set($index, 65535) {
				Ok(values) => values
				Err(_) => return Err(Invalid)
			}
		}
	} else {
		for i in 0..<count {
			point = lo + fuzz_offset(i.to_i64_wrap(), denominator, span)
			value = height(lo_value.div(Fixed.from_int(point))?)?
			$heights = $heights.append(value)
		}
	}
	Ok({ heights: $heights, x_min: lo_value, x_max: hi_value, discrete: length <= capacity })
}

binomial : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
binomial = |trials, p, capacity| {
	n = trials.to_int_trunc()
	if n < 0 or n > 2097152 or !trials.is_eq(Fixed.from_int(n)) or p.parts().0 < 0 or p.compare(one) > 0 return Err(Invalid)
	check_parameter(p, -1000000, 0, Bool.False)?
	if n == 0 or p.is_zero() or p.is_eq(one) {
		x = if p.is_eq(one) trials else Fixed.zero
		return Ok({ heights: [65535], x_min: x, x_max: x, discrete: Bool.True })
	}
	q = one.sub(p)?
	mid = Fixed.from_int(n + 1).mul(p)?.to_int_trunc()
	mode = if mid < n mid else n
	radius = six.mul(trials.mul(p)?.mul(q)?.sqrt()?)?.to_int_trunc() + 1
	minimum = if mode > radius mode - radius else 0
	maximum = if mode + radius < n mode + radius else n
	span = (maximum - minimum).to_u64_wrap()
	count = if span + 1 < capacity span + 1 else capacity
	odds = p.div(q)?
	var $probability = one
	var $current = mode
	while $current > minimum {
		ratio = Fixed.from_int($current).div(Fixed.from_int(n - $current + 1).mul(odds)?)?
		$probability = $probability.mul(ratio)?
		$current = $current - 1
	}
	var $heights = []
	den = count - 1
	for i in 0 ..< count {
		target = minimum + ((i * span + den / 2) / den).to_i64_wrap()
		while $current < target {
			$current = $current + 1
			$probability = if $current == mode one else
				$probability.mul(Fixed.from_int(n - $current + 1).mul(odds)?.div(Fixed.from_int($current))?)?
		}
		$heights = $heights.append(height($probability)?)
	}
	Ok({ heights: $heights, x_min: Fixed.from_int(minimum), x_max: Fixed.from_int(maximum), discrete: span < capacity })
}

student_t : Fixed, Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
student_t = |degrees, scale, location, count| {
	check_parameter(degrees, 0, 20, Bool.True)?
	check_parameter(scale, -20, 20, Bool.True)?
	check_parameter(location, -1000000, 20, Bool.False)?
	radius = six.add(six.div(degrees)?)?
	power = degrees.add(one)?.div(two)?.neg()
	last = (count - 1).to_i64_wrap()
	var $heights = []
	for i in 0 ..< count {
		t = radius.mul(Fixed.from_int(2 * i.to_i64_wrap() - last).div(Fixed.from_int(last))?)?
		log = one.add(t.mul(t)?.div(degrees)?)?.ln()?
		$heights = $heights.append(height(power.mul(log)?.exp()?)?)
	}
	spread = radius.mul(scale)?
	Ok({ heights: $heights, x_min: location.sub(spread)?, x_max: location.add(spread)?, discrete: Bool.False })
}

pareto : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
pareto = |shape, scale, count| {
	end_ratio = Fixed.from_int(100).ln()?.div(shape)?.exp()?
	spread = end_ratio.sub(one)?
	power = shape.add(one)?
	var $heights = []
	for i in 0 ..< count {
		ratio = one.add(spread.mul(fraction(i, count - 1)?)?)?
		value = power.mul(ratio.ln()?)?.neg().exp()?
		$heights = $heights.append(height(value)?)
	}
	Ok({ heights: $heights, x_min: scale, x_max: scale.mul(end_ratio)?, discrete: Bool.False })
}

zipf : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
zipf = |shape, ranks, capacity| {
	check_parameter(shape, -3, 1, Bool.True)?
	check_parameter(ranks, 0, 20, Bool.True)?
	n = ranks.to_int_trunc()
	if n > 1048576 or !ranks.is_eq(Fixed.from_int(n)) or shape.compare(two) > 0 return Err(Invalid)
	if n == 1 return Ok({ heights: [65535], x_min: one, x_max: one, discrete: Bool.True })
	total = n.to_u64_wrap()
	count = if total < capacity total else capacity
	den = count - 1
	var $heights = []
	for i in 0 ..< count {
		rank = 1 + (i * (total - 1) + den / 2) / den
		value = shape.mul(Fixed.from_int(rank.to_i64_wrap()).ln()?)?.neg().exp()?
		$heights = $heights.append(height(value)?)
	}
	Ok({ heights: $heights, x_min: one, x_max: ranks, discrete: total <= capacity })
}

one : Fixed
one = Fixed.from_int(1)

two : Fixed
two = Fixed.from_int(2)

six : Fixed
six = Fixed.from_int(6)

check_parameter : Fixed, I32, I32, Bool -> Try({}, [Invalid, Numeric])
check_parameter = |value, minimum, maximum, positive| {
	(m, e) = value.parts()
	if positive and m <= 0 Err(Invalid)
	else if m != 0 and (e < minimum or e > maximum) Err(Numeric)
	else Ok({})
}

fraction : U64, U64 -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
fraction = |index, denominator| Fixed.from_int(index.to_i64_wrap()).div(Fixed.from_int(denominator.to_i64_wrap()))

height : Fixed -> Try(U16, [Invalid, Numeric])
height = |value| {
	(m, _) = value.parts()
	if m <= 0 Ok(0)
	else if value.compare(one) >= 0 Ok(65535)
		else {
			integer = value.mul(Fixed.from_int(65535))?.to_int_trunc()
			Ok(if integer <= 0 0 else if integer >= 65535 65535 else integer.to_u16_wrap())
		}
}

relative : Fixed, Fixed -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
relative = |score, maximum| {
	difference = score.sub(maximum)?
	(m, _) = difference.parts()
	if m >= 0 Ok(one)
	else if difference.compare(Fixed.from_int(-64)) < 0 Ok(Fixed.zero)
	else difference.exp()
}

normal : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
normal = |mean, stddev, count| {
	four = Fixed.from_int(4)
	spread = four.mul(stddev)?
	var $heights = []
	for index in 0..<count {
		z = Fixed.from_int(8).mul(fraction(index, count - 1)?)?.sub(four)?
		score = z.mul(z)?.div(two)?.neg()
		$heights = $heights.append(height(score.exp()?)?)
	}
	Ok({ heights: $heights, x_min: mean.sub(spread)?, x_max: mean.add(spread)?, discrete: Bool.False })
}

exponential : Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
exponential = |rate, count| {
	var $heights = []
	for index in 0..<count {
		score = six.mul(fraction(index, count - 1)?)?.neg()
		$heights = $heights.append(height(score.exp()?)?)
	}
	Ok({ heights: $heights, x_min: Fixed.zero, x_max: six.div(rate)?, discrete: Bool.False })
}

poisson : Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
poisson = |lambda, capacity| {
	mode = lambda.to_int_trunc()
	radius = six.mul(lambda.sqrt()?)?.to_int_trunc() + 1
	minimum = if mode < radius 0 else mode - radius
	maximum = mode + radius
	integer_count = (maximum - minimum + 1).to_u64_wrap()
	count = if integer_count < capacity integer_count else capacity
	var $probability = one
	var $current = mode
	while $current > minimum {
		$probability = $probability.mul(Fixed.from_int($current).div(lambda)?)?
		$current = $current - 1
	}
	span = (maximum - minimum).to_u64_wrap()
	denominator = count - 1
	var $heights = []
	for index in 0..<count {
		numerator = index * span + denominator.div_by(2)
		target = minimum + numerator.div_by(denominator).to_i64_wrap()
		while $current < target {
			$current = $current + 1
			$probability = $probability.mul(lambda.div(Fixed.from_int($current))?)?
		}
		$heights = $heights.append(height($probability)?)
	}
	Ok({ heights: $heights, x_min: Fixed.from_int(minimum), x_max: Fixed.from_int(maximum), discrete: integer_count <= capacity })
}

geometric : Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
geometric = |p, count| {
	maximum = six.div(p)?
	(_, pe) = p.parts()
	certain = p.is_eq(one)
	log_survival = if certain {
		Fixed.zero
	} else if pe < -4 {
		# Eight log1p terms preserve tiny probabilities without 1-p cancellation.
		var $power = p
		var $sum = p
		for n in 2..=8 {
			$power = $power.mul(p)?
			$sum = $sum.add($power.div(Fixed.from_int(n))?)?
		}
		$sum.neg()
	} else {
		one.sub(p)?.ln()?
	}
	var $heights = []
	for index in 0..<count {
		x = maximum.mul(fraction(index, count - 1)?)?
		(xm, xe) = x.parts()
		k = if xe < 0 Fixed.zero else if xe < 62 {
			Fixed.from_int(xm.shr_wrap((62 - xe).to_u8_wrap()))
		} else x
		value = if certain {
			if k.is_zero() 65535.U16 else 0.U16
		} else height(log_survival.mul(k)?.exp()?)?
		$heights = $heights.append(value)
	}
	Ok({ heights: $heights, x_min: Fixed.zero, x_max: maximum, discrete: Bool.False })
}

log_normal_score : Fixed, Fixed, U64, U64 -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
log_normal_score = |sigma_squared, scaled, index, denominator| {
	x = scaled.mul(fraction(index, denominator)?)?
	shifted = x.ln()?.add(sigma_squared)?
	Ok(shifted.mul(shifted)?.div(two.mul(sigma_squared)?)?.neg())
}

log_normal : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
log_normal = |mean, stddev, count| {
	unbounded = stddev.mul(Fixed.from_int(13))?.div(Fixed.from_int(8))?
	twenty = Fixed.from_int(20)
	span = if unbounded.compare(twenty) < 0 unbounded else twenty
	scaled = span.exp()?
	sigma_squared = stddev.mul(stddev)?
	var $scores = []
	for index in 1..<count {
		$scores = $scores.append(log_normal_score(sigma_squared, scaled, index, count - 1)?)
	}
	maximum = maximum_score($scores)?
	var $heights = [0.U16]
	for score in $scores {
		$heights = $heights.append(height(relative(score, maximum)?)?)
	}
	Ok({ heights: $heights, x_min: Fixed.zero, x_max: mean.add(span)?.exp()?, discrete: Bool.False })
}

beta_score : Fixed, Fixed, U64, U64 -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
beta_score = |alpha_minus_one, beta_minus_one, index, count| {
	x = fraction(2 * index + 1, 2 * count)?
	first = alpha_minus_one.mul(x.ln()?)?
	second = beta_minus_one.mul(one.sub(x)?.ln()?)?
	first.add(second)
}

maximum_score : List(Fixed) -> Try(Fixed, [Numeric])
maximum_score = |scores| {
	var $maximum = match scores.first() {
		Ok(value) => value
		Err(_) => return Err(Numeric)
	}
	for score in scores {
		if score.compare($maximum) > 0 {
			$maximum = score
		}
	}
	Ok($maximum)
}

beta : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
beta = |alpha, beta_shape, count| {
	a = alpha.sub(one)?
	b = beta_shape.sub(one)?
	var $scores = []
	for index in 0..<count {
		$scores = $scores.append(beta_score(a, b, index, count)?)
	}
	maximum = maximum_score($scores)?
	var $heights = []
	for score in $scores {
		$heights = $heights.append(height(relative(score, maximum)?)?)
	}
	Ok({ heights: $heights, x_min: Fixed.zero, x_max: one, discrete: Bool.False })
}

gamma : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
gamma = |shape, rate, count| {
	spread = six.mul(shape.sqrt()?)?
	start = shape.sub(spread)?
	minimum = if start.parts().0 < 0 Fixed.zero else start
	maximum = shape.add(spread)?
	span = maximum.sub(minimum)?
	power = shape.sub(one)?
	var $scores = []
	for index in 0..<count {
		t = minimum.add(span.mul(fraction(2 * index + 1, 2 * count)?)?)?
		$scores = $scores.append(power.mul(t.ln()?)?.sub(t)?)
	}
	peak = maximum_score($scores)?
	var $heights = []
	for score in $scores {
		$heights = $heights.append(height(relative(score, peak)?)?)
	}
	Ok({ heights: $heights, x_min: minimum.div(rate)?, x_max: maximum.div(rate)?, discrete: Bool.False })
}

weibull : Fixed, Fixed, U64 -> Try(Chart, [Invalid, Numeric, DivisionByZero])
weibull = |shape, scale, count| {
	(minimum, maximum) = if shape.compare(one) < 0 {
		(Fixed.zero, Fixed.from_int(4))
	} else {
		spread = six.div(shape)?
		start = one.sub(spread)?
		(if start.parts().0 < 0 Fixed.zero else start, one.add(spread)?)
	}
	span = maximum.sub(minimum)?
	power = shape.sub(one)?
	var $scores = []
	for index in 0..<count {
		t = minimum.add(span.mul(fraction(2 * index + 1, 2 * count)?)?)?
		log = t.ln()?
		falloff = shape.mul(log)?.exp()?
		$scores = $scores.append(power.mul(log)?.sub(falloff)?)
	}
	peak = maximum_score($scores)?
	var $heights = []
	for score in $scores {
		$heights = $heights.append(height(relative(score, peak)?)?)
	}
	Ok({ heights: $heights, x_min: minimum.mul(scale)?, x_max: maximum.mul(scale)?, discrete: Bool.False })
}
