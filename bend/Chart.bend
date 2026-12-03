# Canonical chart model: relative integer heights and exact numerical bounds.
# No terminal detection, image encoding, byte output or ambient randomness.
import Base
import ./Core.bend as Core
import ./Fixed.bend as Fixed
import ./Count.bend as Count
import ./Decimal.bend as Decimal
import ./Geometric.bend as Geometric
import ./FuzzRanges.bend as FuzzRanges

type Chart is Data:
	Chart{heights: List<&2, U32>, minimum: Fixed.Fixed, maximum: Fixed.Fixed, discrete: Bool}

type Scores is Data:
	Scores{kind: U32, a: Fixed.Fixed, b: Fixed.Fixed, count: Nat, certain: Bool}

def valid_parameter(+value: Fixed.Fixed, +minimum: U32, +maximum: U32, +positive: Bool) -> Result<&2, &2, U32, Unit>:
	Count.guard(Unit, Fixed.valid(value) && (Bool.not(positive) || (Bool.not(Fixed.is_negative(value)) && Bool.not(Fixed.is_zero(value)))), u =>
		Fixed.branch(Result<&2, &2, U32, Unit>, Fixed.exponent_in(value, minimum, maximum), u => Done{Unit{}}, u => Fail{5}))

def ratio(index: Nat, denominator: Nat) -> Result<&2, &2, U32, Fixed.Fixed>:
	do Result<&2, &2, U32, Fixed.Fixed>:
		a : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(index))
		b : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(denominator))
		Fixed.div(a, b)

def height(+value: Fixed.Fixed) -> Result<&2, &2, U32, U32>:
	Fixed.branch(Result<&2, &2, U32, U32>, Fixed.is_negative(value) || Fixed.is_zero(value), u => Done{0},
		u => Fixed.branch(Result<&2, &2, U32, U32>, Bool.not(Fixed.less(value, Fixed.one())), u => Done{65535}, u => (
			do Result<&2, &2, U32, U32>:
				scaled : Fixed.Fixed <- Fixed.mul(value, Fixed.small(65535))
				return Decimal.exponent_low(Fixed.to_int_trunc(scaled))
		)))

def relative(score: Fixed.Fixed, maximum: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	do Result<&2, &2, U32, Fixed.Fixed>:
		+difference : Fixed.Fixed <- Fixed.sub(score, maximum)
		Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, Bool.not(Fixed.is_negative(difference)), u => Done{Fixed.one()},
			u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, Fixed.less(difference, Fixed.neg(Fixed.small(64))),
				u => Done{Fixed.zero()}, u => Fixed.exp(difference)))

# For k >= 2^62, the fixed grid is already integral. Do not use the public
# portable-integer conversion, whose 2^53 clamp is intentionally different.
def floor_positive(value: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match value:
		case Fixed.Fixed{+m, +e}:
			Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_ge(e, 2147483648), u => Done{Fixed.zero()},
				u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_lt(e, 62),
					u => Fixed.from_int(Fixed.shr(m, U32.to_nat((62 - e : U32)))), u => Done{value}))

def score(plan: Scores, +index: Nat) -> Result<&2, &2, U32, Fixed.Fixed>:
	match plan:
		case Scores{+kind, +a, +b, +count, certain}:
			Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_eq(kind, 0), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					part : Fixed.Fixed <- ratio(index, Nat.sub(count, 1n))
					scaled : Fixed.Fixed <- Fixed.mul(Fixed.small(8), part)
					+z : Fixed.Fixed <- Fixed.sub(scaled, Fixed.small(4))
					square : Fixed.Fixed <- Fixed.mul(z, z)
					value : Fixed.Fixed <- Fixed.div(square, Fixed.small(2))
					return Fixed.neg(value)
			), u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_eq(kind, 1), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					part : Fixed.Fixed <- ratio(index, Nat.sub(count, 1n))
					value : Fixed.Fixed <- Fixed.mul(Fixed.small(6), part)
					return Fixed.neg(value)
			), u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_eq(kind, 2), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					part : Fixed.Fixed <- ratio(index, Nat.sub(count, 1n))
					x : Fixed.Fixed <- Fixed.mul(b, part)
					log : Fixed.Fixed <- Fixed.ln(x)
					+shifted : Fixed.Fixed <- Fixed.add(log, a)
					square : Fixed.Fixed <- Fixed.mul(shifted, shifted)
					denominator : Fixed.Fixed <- Fixed.mul(Fixed.small(2), a)
					value : Fixed.Fixed <- Fixed.div(square, denominator)
					return Fixed.neg(value)
			), u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, U32.is_eq(kind, 3), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					+x : Fixed.Fixed <- ratio(Nat.add(Nat.mul(index, 2n), 1n), Nat.mul(count, 2n))
					log : Fixed.Fixed <- Fixed.ln(x)
					first : Fixed.Fixed <- Fixed.mul(a, log)
					complement : Fixed.Fixed <- Fixed.sub(Fixed.one(), x)
					log_second : Fixed.Fixed <- Fixed.ln(complement)
					second : Fixed.Fixed <- Fixed.mul(b, log_second)
					Fixed.add(first, second)
			), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					part : Fixed.Fixed <- ratio(index, Nat.sub(count, 1n))
					x : Fixed.Fixed <- Fixed.mul(b, part)
					k : Fixed.Fixed <- floor_positive(x)
					Fixed.mul(a, k)
			)))))

def point(+plan: Scores, +index: Nat) -> Result<&2, &2, U32, U32>:
	match plan:
		case Scores{kind, a, b, count, +certain}:
			Fixed.branch(Result<&2, &2, U32, U32>, certain,
				u => (
					do Result<&2, &2, U32, U32>:
						part : Fixed.Fixed <- ratio(index, Nat.sub(count, 1n))
						x : Fixed.Fixed <- Fixed.mul(b, part)
						k : Fixed.Fixed <- floor_positive(x)
						return Core.choose_word(Fixed.is_zero(k), 65535, 0)
				), u => (
					do Result<&2, &2, U32, U32>:
						value : Fixed.Fixed <- score(plan, index)
						rel : Fixed.Fixed <- Fixed.exp(value)
						height(rel)
				))

def heights(fuel: Nat, +index: Nat, +plan: Scores) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, U32>>:
				first : U32 <- point(plan, index)
				rest : List<&2, U32> <- heights(p, Nat.add(index, 1n), plan)
				return Con{first, rest}

def scores(fuel: Nat, +index: Nat, +plan: Scores) -> Result<&2, &2, U32, List<&2, Fixed.Fixed>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, Fixed.Fixed>>:
				first : Fixed.Fixed <- score(plan, index)
				rest : List<&2, Fixed.Fixed> <- scores(p, Nat.add(index, 1n), plan)
				return Con{first, rest}

def maximum_go(values: List<&2, Fixed.Fixed>, +best: Fixed.Fixed) -> Fixed.Fixed:
	match values:
		case Nil{}:
			best
		case Con{+head, tail}:
			maximum_go(tail, Fixed.branch(Fixed.Fixed, Fixed.less(best, head), u => head, u => best))

def maximum(values: List<&2, Fixed.Fixed>) -> Result<&2, &2, U32, Fixed.Fixed>:
	match values:
		case Nil{}:
			Fail{5}
		case Con{head, tail}:
			Done{maximum_go(tail, head)}

def normalized(values: List<&2, Fixed.Fixed>, +largest: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match values:
		case Nil{}:
			Done{Nil{}}
		case Con{head, tail}:
			do Result<&2, &2, U32, List<&2, U32>>:
				rel : Fixed.Fixed <- relative(head, largest)
				first : U32 <- height(rel)
				rest : List<&2, U32> <- normalized(tail, largest)
				return Con{first, rest}

def normal(+mean: Fixed.Fixed, stddev: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		+spread : Fixed.Fixed <- Fixed.mul(Fixed.small(4), stddev)
		values : List<&2, U32> <- heights(count, 0n, Scores{0, Fixed.zero(), Fixed.zero(), count, False{}})
		minimum : Fixed.Fixed <- Fixed.sub(mean, spread)
		maximum : Fixed.Fixed <- Fixed.add(mean, spread)
		return Chart{values, minimum, maximum, False{}}

def exponential(rate: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		values : List<&2, U32> <- heights(count, 0n, Scores{1, Fixed.zero(), Fixed.zero(), count, False{}})
		maximum : Fixed.Fixed <- Fixed.div(Fixed.small(6), rate)
		return Chart{values, Fixed.zero(), maximum, False{}}

def poisson_down(fuel: Nat, +current: Nat, +lambda: Fixed.Fixed, probability: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match fuel:
		case 0n:
			Done{probability}
		case 1n+p:
			do Result<&2, &2, U32, Fixed.Fixed>:
				value : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(current))
				factor : Fixed.Fixed <- Fixed.div(value, lambda)
				next : Fixed.Fixed <- Fixed.mul(probability, factor)
				poisson_down(p, Nat.sub(current, 1n), lambda, next)

def poisson_up(fuel: Nat, +current: Nat, +lambda: Fixed.Fixed, probability: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match fuel:
		case 0n:
			Done{probability}
		case 1n+p:
			do Result<&2, &2, U32, Fixed.Fixed>:
				+next_index : Nat = Nat.add(current, 1n)
				value : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(next_index))
				factor : Fixed.Fixed <- Fixed.div(lambda, value)
				next : Fixed.Fixed <- Fixed.mul(probability, factor)
				poisson_up(p, next_index, lambda, next)

def poisson_heights(fuel: Nat, +index: Nat, +span: Nat, +denominator: Nat, +minimum: Nat, +current: Nat, +lambda: Fixed.Fixed, probability: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, U32>>:
				+target : Nat = Nat.add(minimum, Nat.div(Nat.add(Nat.mul(index, span), Nat.div(denominator, 2n)), denominator))
				+next : Fixed.Fixed <- poisson_up(Nat.sub(target, current), current, lambda, probability)
				first : U32 <- height(next)
				rest : List<&2, U32> <- poisson_heights(p, Nat.add(index, 1n), span, denominator, minimum, target, lambda, next)
				return Con{first, rest}

def poisson(+lambda: Fixed.Fixed, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		root : Fixed.Fixed <- Fixed.sqrt(lambda)
		spread : Fixed.Fixed <- Fixed.mul(Fixed.small(6), root)
		+mode : Nat = U32.to_nat(Decimal.exponent_low(Fixed.to_int_trunc(lambda)))
		+radius : Nat = Nat.add(U32.to_nat(Decimal.exponent_low(Fixed.to_int_trunc(spread))), 1n)
		+minimum : Nat = Nat.sub(mode, radius)
		+maximum : Nat = Nat.add(mode, radius)
		+span : Nat = Nat.sub(maximum, minimum)
		+integer_count : Nat = Nat.add(span, 1n)
		+count : Nat = Fixed.branch(Nat, Nat.is_lt(integer_count, capacity), u => integer_count, u => capacity)
		probability : Fixed.Fixed <- poisson_down(Nat.sub(mode, minimum), mode, lambda, Fixed.one())
		values : List<&2, U32> <- poisson_heights(count, 0n, span, Nat.sub(count, 1n), minimum, minimum, lambda, probability)
		lo : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(minimum))
		hi : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(maximum))
		return Chart{values, lo, hi, Nat.is_le(integer_count, capacity)}

def survival_series(fuel: Nat, +index: U32, +p: Fixed.Fixed, power: Fixed.Fixed, sum: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match fuel:
		case 0n:
			Done{Fixed.neg(sum)}
		case 1n+r:
			do Result<&2, &2, U32, Fixed.Fixed>:
				+next_power : Fixed.Fixed <- Fixed.mul(power, p)
				term : Fixed.Fixed <- Fixed.div(next_power, Fixed.small(index))
				next_sum : Fixed.Fixed <- Fixed.add(sum, term)
				survival_series(r, (index + 1 : U32), p, next_power, next_sum)

def log_survival(+p: Fixed.Fixed, +certain: Bool) -> Result<&2, &2, U32, Fixed.Fixed>:
	Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, certain, u => Done{Fixed.zero()},
		u => Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, Fixed.less(p, Fixed.Fixed{Core.Wide{1073741824, 0}, 4294967292}),
			u => survival_series(7n, 2, p, p, p), u => (
				do Result<&2, &2, U32, Fixed.Fixed>:
					complement : Fixed.Fixed <- Fixed.sub(Fixed.one(), p)
					Fixed.ln(complement)
			)))

def geometric(+p: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		+maximum : Fixed.Fixed <- Fixed.div(Fixed.small(6), p)
		+certain : Bool = Bool.not(Fixed.less(p, Fixed.one()))
		survival : Fixed.Fixed <- log_survival(p, certain)
		values : List<&2, U32> <- heights(count, 0n, Scores{4, survival, maximum, count, certain})
		return Chart{values, Fixed.zero(), maximum, False{}}

def log_normal(mean: Fixed.Fixed, +stddev: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		numerator : Fixed.Fixed <- Fixed.mul(stddev, Fixed.small(13))
		+unbounded : Fixed.Fixed <- Fixed.div(numerator, Fixed.small(8))
		+span : Fixed.Fixed = Fixed.branch(Fixed.Fixed, Fixed.less(unbounded, Fixed.small(20)), u => unbounded, u => Fixed.small(20))
		scaled : Fixed.Fixed <- Fixed.exp(span)
		sigma_squared : Fixed.Fixed <- Fixed.mul(stddev, stddev)
		+values : List<&2, Fixed.Fixed> <- scores(Nat.sub(count, 1n), 1n, Scores{2, sigma_squared, scaled, count, False{}})
		largest : Fixed.Fixed <- maximum(values)
		rel : List<&2, U32> <- normalized(values, largest)
		hi_log : Fixed.Fixed <- Fixed.add(mean, span)
		hi : Fixed.Fixed <- Fixed.exp(hi_log)
		return Chart{Con{0, rel}, Fixed.zero(), hi, False{}}

def beta(alpha: Fixed.Fixed, beta_shape: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		a : Fixed.Fixed <- Fixed.sub(alpha, Fixed.one())
		b : Fixed.Fixed <- Fixed.sub(beta_shape, Fixed.one())
		+values : List<&2, Fixed.Fixed> <- scores(count, 0n, Scores{3, a, b, count, False{}})
		largest : Fixed.Fixed <- maximum(values)
		rel : List<&2, U32> <- normalized(values, largest)
		return Chart{rel, Fixed.zero(), Fixed.one(), False{}}

type MidpointDecay is Data:
	Linear{}
	Power{shape: Fixed.Fixed}

def midpoint_decay(decay: MidpointDecay, t: Fixed.Fixed, log: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match decay:
		case Linear{}:
			Done{t}
		case Power{shape}:
			do Result<&2, &2, U32, Fixed.Fixed>:
				exponent : Fixed.Fixed <- Fixed.mul(shape, log)
				Fixed.exp(exponent)

def midpoint_scores(fuel: Nat, +index: Nat, +count: Nat, +lower: Fixed.Fixed, +span: Fixed.Fixed, +power: Fixed.Fixed, +decay: MidpointDecay) -> Result<&2, &2, U32, List<&2, Fixed.Fixed>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, Fixed.Fixed>>:
				part : Fixed.Fixed <- ratio(Nat.add(Nat.mul(2n, index), 1n), Nat.mul(2n, count))
				step : Fixed.Fixed <- Fixed.mul(span, part)
				+t : Fixed.Fixed <- Fixed.add(lower, step)
				+log : Fixed.Fixed <- Fixed.ln(t)
				scaled : Fixed.Fixed <- Fixed.mul(power, log)
				falloff : Fixed.Fixed <- midpoint_decay(decay, t, log)
				value : Fixed.Fixed <- Fixed.sub(scaled, falloff)
				rest : List<&2, Fixed.Fixed> <- midpoint_scores(p, Nat.add(index, 1n), count, lower, span, power, decay)
				return Con{value, rest}

def gamma(+shape: Fixed.Fixed, +rate: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		root : Fixed.Fixed <- Fixed.sqrt(shape)
		+spread : Fixed.Fixed <- Fixed.mul(Fixed.small(6), root)
		+start : Fixed.Fixed <- Fixed.sub(shape, spread)
		+lower : Fixed.Fixed = Fixed.branch(Fixed.Fixed, Fixed.is_negative(start), u => Fixed.zero(), u => start)
		+upper : Fixed.Fixed <- Fixed.add(shape, spread)
		span : Fixed.Fixed <- Fixed.sub(upper, lower)
		power : Fixed.Fixed <- Fixed.sub(shape, Fixed.one())
		+values : List<&2, Fixed.Fixed> <- midpoint_scores(count, 0n, count, lower, span, power, Linear{})
		largest : Fixed.Fixed <- maximum(values)
		rel : List<&2, U32> <- normalized(values, largest)
		minimum : Fixed.Fixed <- Fixed.div(lower, rate)
		maximum : Fixed.Fixed <- Fixed.div(upper, rate)
		return Chart{rel, minimum, maximum, False{}}

type Bounds is Data:
	Bounds{lower: Fixed.Fixed, upper: Fixed.Fixed}

def weibull_bounds(+shape: Fixed.Fixed) -> Result<&2, &2, U32, Bounds>:
	Fixed.branch(Result<&2, &2, U32, Bounds>, Fixed.less(shape, Fixed.one()),
		u => Done{Bounds{Fixed.zero(), Fixed.small(4)}}, u => (
			do Result<&2, &2, U32, Bounds>:
				+spread : Fixed.Fixed <- Fixed.div(Fixed.small(6), shape)
				+start : Fixed.Fixed <- Fixed.sub(Fixed.one(), spread)
				lower : Fixed.Fixed = Fixed.branch(Fixed.Fixed, Fixed.is_negative(start), u => Fixed.zero(), u => start)
				upper : Fixed.Fixed <- Fixed.add(Fixed.one(), spread)
				return Bounds{lower, upper}
		))

def weibull_rel(bounds: Bounds, +shape: Fixed.Fixed, +scale: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	match bounds:
		case Bounds{+lower, +upper}:
			do Result<&2, &2, U32, Chart>:
				span : Fixed.Fixed <- Fixed.sub(upper, lower)
				power : Fixed.Fixed <- Fixed.sub(shape, Fixed.one())
				+values : List<&2, Fixed.Fixed> <- midpoint_scores(count, 0n, count, lower, span, power, Power{shape})
				largest : Fixed.Fixed <- maximum(values)
				rel : List<&2, U32> <- normalized(values, largest)
				minimum : Fixed.Fixed <- Fixed.mul(lower, scale)
				maximum : Fixed.Fixed <- Fixed.mul(upper, scale)
				return Chart{rel, minimum, maximum, False{}}

def positive(+value: Fixed.Fixed) -> Bool:
	Bool.not(Fixed.is_negative(value)) && Bool.not(Fixed.is_zero(value))

def normal_checked(+a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, positive(b), u => (
		do Result<&2, &2, U32, Chart>:
			va : Unit <- valid_parameter(a, 4293967296, 1000000, False{})
			vb : Unit <- valid_parameter(b, 4293967296, 1000000, True{})
			normal(a, b, count)
	))

def log_normal_checked(+a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, positive(b), u => (
		do Result<&2, &2, U32, Chart>:
			va : Unit <- valid_parameter(a, 4293967296, 27, False{})
			vb : Unit <- valid_parameter(b, 4293967296, 23, True{})
			log_normal(a, b, count)
	))

def beta_checked(+a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, positive(a) && positive(b), u => (
		do Result<&2, &2, U32, Chart>:
			va : Unit <- valid_parameter(a, 4294967276, 20, True{})
			vb : Unit <- valid_parameter(b, 4294967276, 20, True{})
			beta(a, b, count)
	))

def gamma_checked(+a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, positive(a) && positive(b), u => (
		do Result<&2, &2, U32, Chart>:
			va : Unit <- valid_parameter(a, 4294967276, 20, True{})
			vb : Unit <- valid_parameter(b, 4294967276, 20, True{})
			gamma(a, b, count)
	))

def weibull_checked(+a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, positive(a) && positive(b), u => (
		do Result<&2, &2, U32, Chart>:
			va : Unit <- valid_parameter(a, 4294967293, 20, True{})
			vb : Unit <- valid_parameter(b, 4294967276, 20, True{})
			bounds : Bounds <- weibull_bounds(a)
			weibull_rel(bounds, a, b, count)
	))

def power_height(base: Fixed.Fixed, power: Fixed.Fixed) -> Result<&2, &2, U32, U32>:
	do Result<&2, &2, U32, U32>:
		log : Fixed.Fixed <- Fixed.ln(base)
		score : Fixed.Fixed <- Fixed.mul(power, log)
		value : Fixed.Fixed <- Fixed.exp(Fixed.neg(score))
		height(value)

def pareto_heights(fuel: Nat, +index: Nat, +den: Nat, +span: Fixed.Fixed, +power: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, U32>>:
				part : Fixed.Fixed <- ratio(index, den)
				shift : Fixed.Fixed <- Fixed.mul(span, part)
				base : Fixed.Fixed <- Fixed.add(Fixed.one(), shift)
				h : U32 <- power_height(base, power)
				tail : List<&2, U32> <- pareto_heights(p, Nat.add(index, 1n), den, span, power)
				return Con{h, tail}

def pareto_checked(+shape: Fixed.Fixed, +scale: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		a : Unit <- valid_parameter(shape, 0, 20, True{})
		b : Unit <- valid_parameter(scale, 4294967276, 20, True{})
		log : Fixed.Fixed <- Fixed.ln(Fixed.small(100))
		score : Fixed.Fixed <- Fixed.div(log, shape)
		+end_ratio : Fixed.Fixed <- Fixed.exp(score)
		span : Fixed.Fixed <- Fixed.sub(end_ratio, Fixed.one())
		power : Fixed.Fixed <- Fixed.add(shape, Fixed.one())
		heights : List<&2, U32> <- pareto_heights(count, 0n, Nat.sub(count, 1n), span, power)
		maximum : Fixed.Fixed <- Fixed.mul(scale, end_ratio)
		return Chart{heights, scale, maximum, False{}}

def zipf_heights(fuel: Nat, +index: Nat, +den: Nat, +span: Nat, +shape: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+p:
			do Result<&2, &2, U32, List<&2, U32>>:
				rank : Nat = Nat.add(1n, Nat.div(Nat.add(Nat.mul(index, span), Nat.div(den, 2n)), den))
				base : Fixed.Fixed <- Fixed.from_int(Count.nat_wide(rank))
				h : U32 <- power_height(base, shape)
				tail : List<&2, U32> <- zipf_heights(p, Nat.add(index, 1n), den, span, shape)
				return Con{h, tail}

def zipf_chart(+shape: Fixed.Fixed, ranks: Fixed.Fixed, +n: Nat, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	match n:
		case 0n:
			Fail{1}
		case 1n:
			Done{Chart{Con{65535, Nil{}}, Fixed.one(), ranks, True{}}}
		case 2n+p:
			do Result<&2, &2, U32, Chart>:
				+n : Nat = 2n+p
				+discrete : Bool = Nat.is_le(n, capacity)
				+count : Nat = Fixed.branch(Nat, discrete, u => n, u => capacity)
				heights : List<&2, U32> <- zipf_heights(count, 0n, Nat.sub(count, 1n), Nat.sub(n, 1n), shape)
				return Chart{heights, Fixed.one(), ranks, discrete}

def zipf_checked(+shape: Fixed.Fixed, +ranks: Fixed.Fixed, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		a : Unit <- valid_parameter(shape, 4294967293, 1, True{})
		b : Unit <- valid_parameter(ranks, 0, 20, True{})
		+n : U32 = Decimal.exponent_low(Fixed.to_int_trunc(ranks))
		+exact : Fixed.Fixed = Fixed.small(n)
		valid : Bool = U32.is_le(n, 1048576) && Bool.not(Fixed.less(ranks, exact) || Fixed.less(exact, ranks) || Fixed.less(Fixed.small(2), shape))
		Count.guard(Chart, valid, u => zipf_chart(shape, ranks, U32.to_nat(n), capacity))

type Bin is Data:
	Bin{n: Nat, mode: Nat, odds: Fixed.Fixed}

def bin_down(fuel: Nat, +k: Nat, +params: Bin, probability: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match fuel:
		case 0n:
			Done{probability}
		case 1n+rest:
			match params:
				case Bin{+n, +mode, +odds}:
					do Result<&2, &2, U32, Fixed.Fixed>:
						weighted : Fixed.Fixed <- Fixed.mul(Fixed.small(U32.from_nat(Nat.add(Nat.sub(n, k), 1n))), odds)
						factor : Fixed.Fixed <- Fixed.div(Fixed.small(U32.from_nat(k)), weighted)
						next : Fixed.Fixed <- Fixed.mul(probability, factor)
						bin_down(rest, Nat.sub(k, 1n), Bin{n, mode, odds}, next)

def bin_step(+k: Nat, n: Nat, mode: Nat, odds: Fixed.Fixed, probability: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	Fixed.branch(Result<&2, &2, U32, Fixed.Fixed>, Nat.is_eq(k, mode), u => Done{Fixed.one()}, u => (
		do Result<&2, &2, U32, Fixed.Fixed>:
			weighted : Fixed.Fixed <- Fixed.mul(Fixed.small(U32.from_nat(Nat.add(Nat.sub(n, k), 1n))), odds)
			factor : Fixed.Fixed <- Fixed.div(weighted, Fixed.small(U32.from_nat(k)))
			Fixed.mul(probability, factor)
	))

def bin_up(fuel: Nat, +k: Nat, +params: Bin, probability: Fixed.Fixed) -> Result<&2, &2, U32, Fixed.Fixed>:
	match fuel:
		case 0n:
			Done{probability}
		case 1n+rest:
			match params:
				case Bin{+n, +mode, +odds}:
					do Result<&2, &2, U32, Fixed.Fixed>:
						next : Fixed.Fixed <- bin_step(k, n, mode, odds, probability)
						bin_up(rest, Nat.add(k, 1n), Bin{n, mode, odds}, next)

def bin_heights(fuel: Nat, +index: Nat, +span: Nat, +den: Nat, +lo: Nat, +current: Nat, +params: Bin, probability: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+rest:
			do Result<&2, &2, U32, List<&2, U32>>:
				+target : Nat = Nat.add(lo, Nat.div(Nat.add(Nat.mul(index, span), Nat.div(den, 2n)), den))
				+next : Fixed.Fixed <- bin_up(Nat.sub(target, current), Nat.add(current, 1n), params, probability)
				h : U32 <- height(next)
				tail : List<&2, U32> <- bin_heights(rest, Nat.add(index, 1n), span, den, lo, target, params, next)
				return Con{h, tail}

def bin_curve(+n: Nat, trials: Fixed.Fixed, +p: Fixed.Fixed, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		+q : Fixed.Fixed <- Fixed.sub(Fixed.one(), p)
		variate : Fixed.Fixed <- Fixed.mul(trials, p)
		variance : Fixed.Fixed <- Fixed.mul(variate, q)
		root : Fixed.Fixed <- Fixed.sqrt(variance)
		spread : Fixed.Fixed <- Fixed.mul(Fixed.small(6), root)
		center : Fixed.Fixed <- Fixed.mul(Fixed.small(U32.from_nat(Nat.add(n, 1n))), p)
		+raw_mode : Nat = U32.to_nat(Decimal.exponent_low(Fixed.to_int_trunc(center)))
		+mode : Nat = Fixed.branch(Nat, Nat.is_lt(raw_mode, n), u => raw_mode, u => n)
		+radius : Nat = Nat.add(U32.to_nat(Decimal.exponent_low(Fixed.to_int_trunc(spread))), 1n)
		+minimum : Nat = Nat.sub(mode, radius)
		+edge : Nat = Nat.add(mode, radius)
		+maximum : Nat = Fixed.branch(Nat, Nat.is_lt(edge, n), u => edge, u => n)
		+span : Nat = Nat.sub(maximum, minimum)
		+total : Nat = Nat.add(span, 1n)
		+discrete : Bool = Nat.is_le(total, capacity)
		+count : Nat = Fixed.branch(Nat, discrete, u => total, u => capacity)
		odds : Fixed.Fixed <- Fixed.div(p, q)
		+params : Bin = Bin{n, mode, odds}
		probability : Fixed.Fixed <- bin_down(Nat.sub(mode, minimum), mode, params, Fixed.one())
		heights : List<&2, U32> <- bin_heights(count, 0n, span, Nat.sub(count, 1n), minimum, minimum, params, probability)
		return Chart{heights, Fixed.small(U32.from_nat(minimum)), Fixed.small(U32.from_nat(maximum)), discrete}

def binomial_checked(+trials: Fixed.Fixed, +p: Fixed.Fixed, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		+n : U32 = Decimal.exponent_low(Fixed.to_int_trunc(trials))
		+exact : Fixed.Fixed = Fixed.small(n)
		valid : Bool = U32.is_le(n, 2097152) && Bool.not(Fixed.less(trials, exact) || Fixed.less(exact, trials)
			|| Fixed.is_negative(p) || Fixed.less(Fixed.one(), p))
		ok : Unit <- Count.guard(Unit, valid, u => valid_parameter(p, 4293967296, 0, False{}))
		+certain : Bool = Bool.not(Fixed.less(p, Fixed.one()))
		Fixed.branch(Result<&2, &2, U32, Chart>, certain || U32.is_eq(n, 0) || Fixed.is_zero(p), u =>
			Done{Chart{Con{65535, Nil{}},
				Fixed.branch(Fixed.Fixed, certain, v => trials, v => Fixed.zero()),
				Fixed.branch(Fixed.Fixed, certain, v => trials, v => Fixed.zero()), True{}}},
			u => bin_curve(U32.to_nat(n), trials, p, capacity))

def student_heights(fuel: Nat, +index: Nat, +den: Nat, +df: Fixed.Fixed, +radius: Fixed.Fixed, +power: Fixed.Fixed) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+rest:
			do Result<&2, &2, U32, List<&2, U32>>:
				numerator : Fixed.Fixed <- Fixed.from_int(Core.u64_sub(Count.nat_wide(Nat.mul(index, 2n)), Count.nat_wide(den)))
				part : Fixed.Fixed <- Fixed.div(numerator, Fixed.small(U32.from_nat(den)))
				+t : Fixed.Fixed <- Fixed.mul(radius, part)
				square : Fixed.Fixed <- Fixed.mul(t, t)
				relative_square : Fixed.Fixed <- Fixed.div(square, df)
				base : Fixed.Fixed <- Fixed.add(Fixed.one(), relative_square)
				h : U32 <- power_height(base, power)
				tail : List<&2, U32> <- student_heights(rest, Nat.add(index, 1n), den, df, radius, power)
				return Con{h, tail}

def student_checked(+df: Fixed.Fixed, +scale: Fixed.Fixed, +location: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		a : Unit <- valid_parameter(df, 0, 20, True{})
		b : Unit <- valid_parameter(scale, 4294967276, 20, True{})
		c : Unit <- valid_parameter(location, 4293967296, 20, False{})
		tail : Fixed.Fixed <- Fixed.div(Fixed.small(6), df)
		+radius : Fixed.Fixed <- Fixed.add(Fixed.small(6), tail)
		degrees_plus_one : Fixed.Fixed <- Fixed.add(df, Fixed.one())
		power : Fixed.Fixed <- Fixed.div(degrees_plus_one, Fixed.small(2))
		heights : List<&2, U32> <- student_heights(count, 0n, Nat.sub(count, 1n), df, radius, power)
		+span : Fixed.Fixed <- Fixed.mul(radius, scale)
		lo : Fixed.Fixed <- Fixed.sub(location, span)
		hi : Fixed.Fixed <- Fixed.add(location, span)
		return Chart{heights, lo, hi, False{}}

type Through is Data:
	Through{hit: Bool, rest: List<&2, Core.Wide>}

def through(points: List<&2, Core.Wide>, +boundary: Core.Wide, +hit: Bool) -> Through:
	match points:
		case Nil{}:
			Through{hit, Nil{}}
		case Con{+head, +tail}:
			Fixed.branch(Through, FuzzRanges.less(boundary, head), u => Through{hit, Con{head, tail}}, u => through(tail, boundary, True{}))

def midpoint(+lo: Core.Wide, +span: Core.Wide, +index: Nat, +den: Nat) -> Core.Wide:
	+left : Core.Wide = FuzzRanges.grid(index, den, span)
	+right : Core.Wide = FuzzRanges.grid(Nat.add(index, 1n), den, span)
	Core.u64_add(lo, Core.u64_add(left, Fixed.shr(Core.u64_sub(right, left), 1n)))

def visit_through(result: Through, +baseline: U32, visit: List<&2, Core.Wide> -> List<&2, U32>) -> List<&2, U32>:
	match result:
		case Through{hit, rest}:
			Con{Core.choose_word(hit, 65535, baseline), visit(rest)}

def edge_heights(fuel: Nat, +index: Nat, +den: Nat, +lo: Core.Wide, +span: Core.Wide, +baseline: U32, +points: List<&2, Core.Wide>) -> List<&2, U32>:
	match fuel:
		case 0n:
			Nil{}
		case 1n+rest:
			+boundary : Core.Wide = Fixed.branch(Core.Wide, Nat.is_eq(index, den), u => Core.u64_add(lo, span), u => midpoint(lo, span, index, den))
			visit_through(through(points, boundary, False{}), baseline, next =>
				edge_heights(rest, Nat.add(index, 1n), den, lo, span, baseline, next))

def log_heights(fuel: Nat, +index: Nat, +den: Nat, +a: Fixed.Fixed, +lo: Core.Wide, +span: Core.Wide) -> Result<&2, &2, U32, List<&2, U32>>:
	match fuel:
		case 0n:
			Done{Nil{}}
		case 1n+rest:
			do Result<&2, &2, U32, List<&2, U32>>:
				point : Fixed.Fixed <- Fixed.from_int(Core.u64_add(lo, FuzzRanges.grid(index, den, span)))
				relative_mass : Fixed.Fixed <- Fixed.div(a, point)
				h : U32 <- height(relative_mass)
				tail : List<&2, U32> <- log_heights(rest, Nat.add(index, 1n), den, a, lo, span)
				return Con{h, tail}

def fuzz_edge(+lo: Core.Wide, +hi: Core.Wide, +span: Core.Wide, +count: Nat) -> Result<&2, &2, U32, List<&2, U32>>:
	do Result<&2, &2, U32, List<&2, U32>>:
		+points : List<&2, Core.Wide> <- FuzzRanges.anchors(lo, hi)
		+n : Nat = List.length(&2, Core.Wide, points)
		denominator : Fixed.Fixed <- Fixed.from_int(Core.u64_add(span, Count.nat_wide(Nat.add(n, 1n))))
		ratio : Fixed.Fixed <- Fixed.div(Fixed.small(U32.from_nat(n)), denominator)
		baseline : U32 <- height(ratio)
		return edge_heights(count, 0n, Nat.sub(count, 1n), lo, span, baseline, points)

def fuzz_curve(+edge: Bool, +a: Fixed.Fixed, +b: Fixed.Fixed, +lo: Core.Wide, +hi: Core.Wide, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	+span : Core.Wide = Core.u64_sub(hi, lo)
	+total : Core.Wide = Core.u64_add(span, Core.Wide{0, 1})
	+discrete : Bool = Bool.not(Core.u64_lt(Count.nat_wide(capacity), total))
	+count : Nat = Fixed.branch(Nat, discrete, u => U32.to_nat(Decimal.exponent_low(total)), u => capacity)
	Fixed.branch(Result<&2, &2, U32, Chart>, Nat.is_eq(count, 1n), u => Done{Chart{Con{65535, Nil{}}, a, b, discrete}}, u => (
		do Result<&2, &2, U32, Chart>:
			heights : List<&2, U32> <- Fixed.branch(Result<&2, &2, U32, List<&2, U32>>, edge,
				u => fuzz_edge(lo, hi, span, count), u => log_heights(count, 0n, Nat.sub(count, 1n), a, lo, span))
			return Chart{heights, a, b, discrete}
	))

def fuzz_checked(+edge: Bool, +a: Fixed.Fixed, +b: Fixed.Fixed, +capacity: Nat) -> Result<&2, &2, U32, Chart>:
	do Result<&2, &2, U32, Chart>:
		+lo : Core.Wide = Fixed.to_int_trunc(a)
		+hi : Core.Wide = Fixed.to_int_trunc(b)
		+x : Fixed.Fixed <- Fixed.from_int(lo)
		+y : Fixed.Fixed <- Fixed.from_int(hi)
		valid : Bool = FuzzRanges.valid(lo, hi) && (edge || FuzzRanges.less(Core.Wide{0, 0}, lo)) &&
			Bool.not(Fixed.less(a, x) || Fixed.less(x, a) || Fixed.less(b, y) || Fixed.less(y, b))
		Count.guard(Chart, valid, u => fuzz_curve(edge, a, b, lo, hi, capacity))

def sample(+kind: U32, +a: Fixed.Fixed, +b: Fixed.Fixed, +count: Nat) -> Result<&2, &2, U32, Chart>:
	Count.guard(Chart, Fixed.valid(a) && Fixed.valid(b) && Nat.is_ge(count, 2n) && Nat.is_le(count, 4096n), u =>
		Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 1), u => normal_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 4), u => log_normal_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 5), u => beta_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 7), u => gamma_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 8), u => weibull_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 9), u => pareto_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 10), u => zipf_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 11), u => binomial_checked(a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 12), u => student_checked(Fixed.one(), b, a, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 13), u => student_checked(a, b, Fixed.zero(), count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 14), u => fuzz_checked(True{}, a, b, count),
		u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 15), u => fuzz_checked(False{}, a, b, count),
		u => Count.guard(Chart, Fixed.is_zero(b), u =>
			Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 2), u => (
				do Result<&2, &2, U32, Chart>:
					va : Unit <- valid_parameter(a, 4293967296, 1000000, True{})
					exponential(a, count)
			), u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 3), u => (
				do Result<&2, &2, U32, Chart>:
					va : Unit <- valid_parameter(a, 4293967296, 19, True{})
					poisson(a, count)
			), u => Fixed.branch(Result<&2, &2, U32, Chart>, U32.is_eq(kind, 6), u => (
				do Result<&2, &2, U32, Chart>:
					prepared : Geometric.Prepared <- Geometric.prepare(a)
					geometric(a, count)
			), u => Fail{1})))))))))))))))))
