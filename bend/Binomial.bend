import Base
import ./Core.bend as Core
import ./Fixed.bend as Fixed
import ./Draw.bend as Draw
import ./Sampler.bend as Sampler

# An equal digit is the only case that needs more source bytes.
def bernoulli(fuel: Nat, probability: Fixed.Fixed) -> Draw.Program(U32):
	match fuel probability:
		case 0n _:
			Draw.reject(U32, 5)
		case 1n+left Fixed.Fixed{m, e}:
			+scaled : Fixed.Fixed = Fixed.Fixed{m, (e + 32 : U32)}
			+digit = Fixed.to_int_trunc(scaled)
			do Draw.Program<U32>:
				bytes : List<U32> <- Draw.read(4)
				+word : Core.Wide <- Draw.pure(Core.Wide, Core.be_word(bytes, Core.Wide{0, 0}))
				Fixed.branch(Draw.Program(U32), Core.u64_zero(Core.u64_sub(word, digit)), u => (
					do Draw.Program<U32>:
						integer : Fixed.Fixed <- Sampler.arithmetic(Fixed.from_int(digit))
						+residual : Fixed.Fixed <- Sampler.arithmetic(Fixed.sub(scaled, integer))
						Fixed.branch(Draw.Program(U32), Fixed.is_zero(residual),
							x => Draw.pure(U32, 0), x => bernoulli(left, residual))
				), u => Draw.pure(U32, Core.bool_word(Core.u64_lt(word, digit))))

def digits(value: Fixed.Fixed) -> Nat:
	match value:
		case Fixed.Fixed{m, e}:
			U32.to_nat((U32.div((62 - e : U32), 32) + 1 : U32))

def direct(fuel: Nat, +p: Fixed.Fixed, +total: U32) -> Draw.Program(U32):
	match fuel:
		case 0n:
			Draw.pure(U32, total)
		case 1n+left:
			do Draw.Program<U32>:
				success : U32 <- bernoulli(digits(p), p)
				direct(left, p, (total + success : U32))

def conditional(+p: Fixed.Fixed, +pivot: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	do Draw.Program<Fixed.Fixed>:
		numerator : Fixed.Fixed <- Sampler.arithmetic(Fixed.sub(p, pivot))
		denominator : Fixed.Fixed <- Sampler.arithmetic(Fixed.sub(Fixed.one(), pivot))
		Sampler.arithmetic(Fixed.div(numerator, denominator))

type Half is Data:
	Half{trials: U32, p: Fixed.Fixed, total: U32}

def next_half(+a: U32, b: U32, +p: Fixed.Fixed, +pivot: Fixed.Fixed, +total: U32) -> Draw.Program(Half):
	Fixed.branch(Draw.Program(Half), Fixed.less(p, pivot), u => (
		do Draw.Program<Half>:
			q : Fixed.Fixed <- Sampler.arithmetic(Fixed.div(p, pivot))
			return Half{(a - 1 : U32), q, total}
	), u => (
		do Draw.Program<Half>:
			q : Fixed.Fixed <- conditional(p, pivot)
			return Half{(b - 1 : U32), q, (total + a : U32)}
	))

def continue_half(half: Half, retry: U32 -> Fixed.Fixed -> U32 -> Draw.Program(U32)) -> Draw.Program(U32):
	match half:
		case Half{trials, p, total}:
			retry(trials, p, total)

def step(+n: U32, +p: Fixed.Fixed, +total: U32, retry: U32 -> Fixed.Fixed -> U32 -> Draw.Program(U32)) -> Draw.Program(U32):
	+a = (U32.div(n, 2) + 1 : U32)
	+b = (n + 1 - a : U32)
	do Draw.Program<U32>:
		first : Fixed.Fixed <- Sampler.arithmetic(Fixed.from_int(Core.Wide{0, a}))
		last : Fixed.Fixed <- Sampler.arithmetic(Fixed.from_int(Core.Wide{0, b}))
		pivot : Fixed.Fixed <- Sampler.beta(first, last)
		half : Half <- next_half(a, b, p, pivot, total)
		continue_half(half, retry)

def split(fuel: Nat, +n: U32, +p: Fixed.Fixed, +total: U32) -> Draw.Program(U32):
	match fuel:
		case 0n:
			Draw.reject(U32, 5)
		case 1n+left:
			Fixed.branch(Draw.Program(U32), U32.is_eq(n, 0) || Fixed.is_zero(p),
				u => Draw.pure(U32, total),
				u => Fixed.branch(Draw.Program(U32), Bool.not(Fixed.less(p, Fixed.one())),
					u => Draw.pure(U32, (total + n : U32)),
					u => Fixed.branch(Draw.Program(U32), U32.is_le(n, 24),
						u => direct(U32.to_nat(n), p, total),
						u => step(n, p, total, trials => probability => offset => split(left, trials, probability, offset)))))

def sample(+n: U32, +p: Fixed.Fixed) -> Draw.Program(U32):
	valid = U32.is_le(n, 2097152) && Fixed.valid(p) && Bool.not(Fixed.is_negative(p)) && Bool.not(Fixed.less(Fixed.one(), p))
	code = Core.choose_word(valid, Core.choose_word(Fixed.exponent_in(p, 4293967296, 0), 0, 5), 1)
	Sampler.guard(U32, code, u => split(22n, n, p, 0))
