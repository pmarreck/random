# Pure integer sampler plans; only byte requests cross the native adapter.
import Base
import ./Core.bend as Core
import ./Fixed.bend as Fixed
import ./Count.bend as Count
import ./Decimal.bend as Decimal
import ./Draw.bend as Draw
import ./Sampler.bend as Sampler
import ./Selection.bend as Selection

def equal(a: Core.Wide, b: Core.Wide) -> Bool:
	Core.u64_zero(Core.u64_sub(a, b))

def less(+a: Core.Wide, +b: Core.Wide) -> Bool:
	Fixed.branch(Bool, Fixed.negative(a), u => Bool.not(Fixed.negative(b)) || Core.u64_lt(a, b),
		u => Bool.not(Fixed.negative(b)) && Core.u64_lt(a, b))

def valid(+lo: Core.Wide, +hi: Core.Wide) -> Bool:
	Bool.not(less(lo, Core.Wide{4292870144, 0}) || less(Core.Wide{2097152, 0}, hi) || less(hi, lo)) &&
		Core.u64_lt(Core.u64_sub(hi, lo), Core.Wide{2097152, 0})

def one() -> Core.Wide:
	Core.Wide{0, 1}

def pow2(exponent: Nat) -> Core.Wide:
	Fixed.shl(one(), exponent)

def add_inner(+lo: Core.Wide, +hi: Core.Wide, +point: Core.Wide, +tail: List<&2, Core.Wide>) -> List<&2, Core.Wide>:
	Fixed.branch(List<&2, Core.Wide>, less(lo, point) && less(point, hi), u => Con{point, tail}, u => tail)

def neighborhood(+lo: Core.Wide, +hi: Core.Wide, +center: Core.Wide, tail: List<&2, Core.Wide>) -> List<&2, Core.Wide>:
	add_inner(lo, hi, Core.u64_sub(center, one()), add_inner(lo, hi, center,
		add_inner(lo, hi, Core.u64_add(center, one()), tail)))

def positives(fuel: Nat, +exponent: Nat, +lo: Core.Wide, +hi: Core.Wide) -> List<&2, Core.Wide>:
	match fuel:
		case 0n:
			Con{hi, Nil{}}
		case 1n+rest:
			neighborhood(lo, hi, pow2(exponent), positives(rest, Nat.add(exponent, 1n), lo, hi))

def middle(fuel: Nat, +point: Core.Wide, +lo: Core.Wide, +hi: Core.Wide) -> List<&2, Core.Wide>:
	match fuel:
		case 0n:
			positives(51n, 3n, lo, hi)
		case 1n+rest:
			add_inner(lo, hi, point, middle(rest, Core.u64_add(point, one()), lo, hi))

def negatives(fuel: Nat, +lo: Core.Wide, +hi: Core.Wide) -> List<&2, Core.Wide>:
	match fuel:
		case 0n:
			middle(11n, Fixed.opposite(Core.Wide{0, 5}), lo, hi)
		case 1n++rest:
			neighborhood(lo, hi, Fixed.opposite(pow2(Nat.add(rest, 3n))), negatives(rest, lo, hi))

def anchors(+lo: Core.Wide, +hi: Core.Wide) -> Result<&2, &2, U32, List<&2, Core.Wide>>:
	Count.guard(List<&2, Core.Wide>, valid(lo, hi), u =>
		Fixed.branch(Result<&2, &2, U32, List<&2, Core.Wide>>, equal(lo, hi),
			u => Done{Con{lo, Nil{}}}, u => Done{Con{lo, negatives(51n, lo, hi)}}))

def edge_branch(+lo: Core.Wide, +hi: Core.Wide, +points: List<&2, Core.Wide>) -> Draw.Program(Core.Wide):
	do Draw.Program<Core.Wide>:
		branch : Core.Wide <- Sampler.range(Core.Wide{0, 0}, one())
		Fixed.branch(Draw.Program(Core.Wide), Core.u64_zero(branch), u => (
			do Draw.Program<Core.Wide>:
				index : Core.Wide <- Sampler.range(one(), Count.nat_wide(List.length(&2, Core.Wide, points)))
				Draw.checked(&2, Core.Wide, Selection.at(points, Core.u64_sub(index, one())))
		), u => Sampler.range(lo, hi))

def edge(+lo: Core.Wide, +hi: Core.Wide, +points: List<&2, Core.Wide>) -> Draw.Program(Core.Wide):
	Sampler.guard(Core.Wide, Core.choose_word(valid(lo, hi), 0, 1), u =>
		Fixed.branch(Draw.Program(Core.Wide), equal(lo, hi), u => Draw.pure(Core.Wide, lo), u => edge_branch(lo, hi, points)))

def prefer(+value: Core.Wide, +numerator: Core.Wide, again: Unit -> Draw.Program(Core.Wide)) -> Draw.Program(Core.Wide):
	do Draw.Program<Core.Wide>:
		threshold : Core.Wide <- Sampler.range(one(), value)
		Fixed.branch(Draw.Program(Core.Wide), Core.u64_lt(numerator, threshold), again, u => Draw.pure(Core.Wide, value))

def log_loop(fuel: Nat, +lo: Core.Wide, +hi: Core.Wide, +first: U32, +last: U32) -> Draw.Program(Core.Wide):
	match fuel:
		case 0n:
			Draw.reject(Core.Wide, 3)
		case 1n++rest:
			Fixed.branch(Draw.Program(Core.Wide), U32.is_le((last - first : U32), 1), u => (
				do Draw.Program<Core.Wide>:
					value : Core.Wide <- Sampler.range(lo, hi)
					prefer(value, lo, v => log_loop(rest, lo, hi, first, last))
			), u => (
				do Draw.Program<Core.Wide>:
					exponent : Core.Wide <- Sampler.range(Core.Wide{0, first}, Core.Wide{0, last})
					+base : Core.Wide = pow2(U32.to_nat(Decimal.exponent_low(exponent)))
					offset : Core.Wide <- Sampler.range(Core.Wide{0, 0}, Core.u64_sub(base, one()))
					+value : Core.Wide = Core.u64_add(base, offset)
					Fixed.branch(Draw.Program(Core.Wide), Core.u64_lt(value, lo) || Core.u64_lt(hi, value),
						v => log_loop(rest, lo, hi, first, last),
						v => prefer(value, base, w => log_loop(rest, lo, hi, first, last)))
			))

def exponent(value: Fixed.Fixed) -> U32:
	match value:
		case Fixed.Fixed{m, e}:
			e

def log_uniform(+lo: Core.Wide, +hi: Core.Wide) -> Draw.Program(Core.Wide):
	Sampler.guard(Core.Wide, Core.choose_word(valid(lo, hi) && less(Core.Wide{0, 0}, lo), 0, 1), u =>
		Fixed.branch(Draw.Program(Core.Wide), equal(lo, hi), u => Draw.pure(Core.Wide, lo), u => (
			do Draw.Program<Core.Wide>:
				first : Fixed.Fixed <- Draw.checked(&2, Fixed.Fixed, Fixed.from_int(lo))
				last : Fixed.Fixed <- Draw.checked(&2, Fixed.Fixed, Fixed.from_int(hi))
				log_loop(Nat.add(Nat.mul(65536n, 4294967295n), 65535n), lo, hi, exponent(first), exponent(last))
		)))

# Quotient/remainder avoids a 65-bit intermediate. The low limb times a
# chart column (at most 4095) and the combined numerator fit in 44 bits.
def grid(+index: Nat, +den: Nat, span: Core.Wide) -> Core.Wide:
	match span:
		case Core.Wide{hi, lo}:
			+base : Nat = Nat.mul(65536n, 65536n)
			+high : Nat = U32.to_nat(hi)
			+mixed : Nat = Nat.add(Nat.mul(Nat.mod(high, den), base), U32.to_nat(lo))
			+low : Nat = Nat.mul(Nat.div(mixed, den), index)
			+upper : Nat = Nat.add(Nat.mul(Nat.div(high, den), index), Nat.div(low, base))
			rem : Nat = Nat.div(Nat.add(Nat.mul(Nat.mod(mixed, den), index), Nat.div(den, 2n)), den)
			Core.u64_add(Core.Wide{U32.from_nat(upper), U32.from_nat(Nat.mod(low, base))}, Count.nat_wide(rem))
