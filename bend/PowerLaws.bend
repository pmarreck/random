import Base
import ./Core.bend as Core
import ./Fixed.bend as Fixed
import ./Draw.bend as Draw
import ./Count.bend as Count
import ./Sampler.bend as Sampler

type Block is Data:
	Block{start: U32, cumulative: Core.Wide}

type Masses is Data:
	Masses{blocks: List<&2, Block>, total: Core.Wide}

type Zipf is Data:
	Zipf{shape: Fixed.Fixed, ranks: U32, masses: Masses}

def is_one(+x: Fixed.Fixed) -> Bool:
	Bool.not(Fixed.less(x, Fixed.one()) || Fixed.less(Fixed.one(), x))

def pareto_value(+shape: Fixed.Fixed, +scale: Fixed.Fixed, +u: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	Fixed.branch(Draw.Program(Fixed.Fixed), is_one(shape),
		x => Sampler.arithmetic(Fixed.div(scale, u)), x => (
			do Draw.Program<Fixed.Fixed>:
				log : Fixed.Fixed <- Sampler.arithmetic(Fixed.ln(u))
				exponent : Fixed.Fixed <- Sampler.arithmetic(Fixed.div(Fixed.neg(log), shape))
				factor : Fixed.Fixed <- Sampler.arithmetic(Fixed.exp(exponent))
				Sampler.arithmetic(Fixed.mul(scale, factor))
		))

def pareto(+shape: Fixed.Fixed, +scale: Fixed.Fixed) -> Draw.Program(Fixed.Fixed):
	Sampler.guard(Fixed.Fixed, Sampler.parameter(shape, 0, 20, True{}), x =>
		Sampler.guard(Fixed.Fixed, Sampler.parameter(scale, 4294967276, 20, True{}), x => (
			do Draw.Program<Fixed.Fixed>:
				u : Fixed.Fixed <- Sampler.uniform()
				pareto_value(shape, scale, Sampler.nonzero(u))
		)))

def last_block(fuel: Nat, +ranks: U32, +start: U32, +index: U32) -> U32:
	match fuel:
		case 0n:
			index
		case 1n+p:
			+next : U32 = (start + start : U32)
			Fixed.branch(U32, U32.is_le(next, ranks), x =>
				last_block(p, ranks, next, (index + 1 : U32)), x => index)

def grid_units(value: Fixed.Fixed) -> Core.Wide:
	match value:
		case Fixed.Fixed{m, e}:
			Fixed.to_int_trunc(Fixed.Fixed{m, (e + 48 : U32)})

def prepend(block: Block, masses: Masses) -> Masses:
	match masses:
		case Masses{blocks, total}:
			Masses{Con{block, blocks}, total}

def make_blocks(fuel: Nat, +index: U32, +start: U32, +anchor: U32, +slope: Fixed.Fixed, +total: Core.Wide) -> Result<&2, &2, U32, Masses>:
	match fuel:
		case 0n:
			Done{Masses{Nil{}, total}}
		case 1n+p:
			do Result<&2, &2, U32, Masses>:
				offset : Fixed.Fixed <- Fixed.from_int(Core.u64_sub(Core.Wide{0, index}, Core.Wide{0, anchor}))
				exponent : Fixed.Fixed <- Fixed.mul(slope, offset)
				weight : Fixed.Fixed <- Fixed.exp(exponent)
				+next_total : Core.Wide = Core.u64_add(total, grid_units(weight))
				rest : Masses <- make_blocks(p, (index + 1 : U32), (start + start : U32), anchor, slope, next_total)
				return prepend(Block{start, next_total}, rest)

def prepare_zipf(+shape: Fixed.Fixed, +ranks: U32) -> Result<&2, &2, U32, Zipf>:
	Count.guard(Zipf, Fixed.valid(shape) && Bool.not(Fixed.is_zero(shape)) && Bool.not(Fixed.is_negative(shape)) &&
		U32.is_ge(ranks, 1) && U32.is_le(ranks, 1048576), x =>
		Fixed.branch(Result<&2, &2, U32, Zipf>, Fixed.exponent_in(shape, 4294967293, 1) &&
			Bool.not(Fixed.less(Fixed.small(2), shape)), x => (
				do Result<&2, &2, U32, Zipf>:
					+last : U32 = last_block(20n, ranks, 1, 0)
					+slope : Fixed.Fixed <- Fixed.sub(Fixed.one(), shape)
					anchor : U32 = Core.choose_word(Fixed.less(Fixed.zero(), slope), last, 0)
					ln2 : Fixed.Fixed <- Fixed.ln(Fixed.small(2))
					log_slope : Fixed.Fixed <- Fixed.mul(slope, ln2)
					masses : Masses <- make_blocks(U32.to_nat((last + 1 : U32)), 0, 1, anchor, log_slope, Core.Wide{0, 0})
					return Zipf{shape, ranks, masses}
			), x => Fail{5}))

def block_ends(blocks: List<&2, Block>) -> List<&2, Core.Wide>:
	match blocks:
		case Nil{}:
			Nil{}
		case Con{Block{start, cumulative}, tail}:
			Con{cumulative, block_ends(tail)}

def ends(plan: Zipf) -> List<&2, Core.Wide>:
	match plan:
		case Zipf{shape, ranks, Masses{blocks, total}}:
			block_ends(blocks)

def restore_blocks(ends: List<&2, Core.Wide>, +ranks: U32, +start: U32, +previous: Core.Wide) -> Result<&2, &2, U32, Masses>:
	match ends:
		case Nil{}:
			Fixed.branch(Result<&2, &2, U32, Masses>, U32.is_gt(start, ranks),
				x => Done{Masses{Nil{}, previous}}, x => Fail{1})
		case Con{+end, tail}:
			valid = U32.is_le(start, ranks) && Core.u64_lt(previous, end) &&
				Bool.not(Core.u64_lt(Core.Wide{65536, 0}, Core.u64_sub(end, previous)))
			Count.guard(Masses, valid, x => (
				do Result<&2, &2, U32, Masses>:
					rest : Masses <- restore_blocks(tail, ranks, (start + start : U32), end)
					return prepend(Block{start, end}, rest)
			))

def restore_zipf(+shape: Fixed.Fixed, +ranks: U32, ends: List<&2, Core.Wide>) -> Result<&2, &2, U32, Zipf>:
	Count.guard(Zipf, Fixed.valid(shape) && Bool.not(Fixed.is_zero(shape)) && Bool.not(Fixed.is_negative(shape)) &&
		Fixed.exponent_in(shape, 4294967293, 1) && Bool.not(Fixed.less(Fixed.small(2), shape)) &&
		U32.is_ge(ranks, 1) && U32.is_le(ranks, 1048576), x => (
			do Result<&2, &2, U32, Zipf>:
				masses : Masses <- restore_blocks(ends, ranks, 1, Core.Wide{0, 0})
				return Zipf{shape, ranks, masses}
		))

def first_block(blocks: List<&2, Block>, +ticket: Core.Wide) -> U32:
	match blocks:
		case Nil{}:
			0
		case Con{Block{start, cumulative}, tail}:
			Fixed.branch(U32, Core.u64_lt(ticket, cumulative), x => start, x => first_block(tail, ticket))

def zipf_probability(+shape: Fixed.Fixed, low: U32, rank: Core.Wide) -> Draw.Program(Fixed.Fixed):
	do Draw.Program<Fixed.Fixed>:
		first : Fixed.Fixed <- Sampler.arithmetic(Fixed.from_int(Core.Wide{0, low}))
		last : Fixed.Fixed <- Sampler.arithmetic(Fixed.from_int(rank))
		+ratio : Fixed.Fixed <- Sampler.arithmetic(Fixed.div(first, last))
		Fixed.branch(Draw.Program(Fixed.Fixed), is_one(shape),
			x => Draw.pure(Fixed.Fixed, ratio), x => Sampler.arithmetic(Fixed.pow(ratio, shape)))

def zipf_inside(at_start: Bool, shape: Fixed.Fixed, low: U32, +rank: Core.Wide, retry: Unit -> Draw.Program(Core.Wide)) -> Draw.Program(Core.Wide):
	match at_start:
		case True{}:
			Draw.pure(Core.Wide, rank)
		case False{}:
			do Draw.Program<Core.Wide>:
				p : Fixed.Fixed <- zipf_probability(shape, low, rank)
				u : Fixed.Fixed <- Sampler.uniform()
				Fixed.branch(Draw.Program(Core.Wide), Fixed.less(u, p),
					x => Draw.pure(Core.Wide, rank), retry)

def zipf_admit(padding: Bool, at_start: Bool, shape: Fixed.Fixed, low: U32, rank: Core.Wide, retry: Unit -> Draw.Program(Core.Wide)) -> Draw.Program(Core.Wide):
	match padding:
		case True{}:
			retry(Unit{})
		case False{}:
			zipf_inside(at_start, shape, low, rank, retry)

def zipf_candidate(shape: Fixed.Fixed, ranks: U32, +low: U32, rank: Core.Wide, retry: Unit -> Draw.Program(Core.Wide)) -> Draw.Program(Core.Wide):
	match rank:
		case Core.Wide{hi, +lo}:
			zipf_admit(U32.is_gt(lo, ranks), U32.is_eq(lo, low), shape, low, Core.Wide{hi, lo}, retry)

def zipf_attempt(plan: Zipf, retry: Unit -> Draw.Program(Core.Wide)) -> Draw.Program(Core.Wide):
	match plan:
		case Zipf{shape, ranks, Masses{blocks, total}}:
			do Draw.Program<Core.Wide>:
				ticket : Core.Wide <- Sampler.range(Core.Wide{0, 0}, Core.u64_sub(total, Core.Wide{0, 1}))
				+low : U32 = first_block(blocks, ticket)
				Sampler.guard(Core.Wide, Core.choose_word(U32.is_eq(low, 0), 5, 0), x => (
					do Draw.Program<Core.Wide>:
						rank : Core.Wide <- Sampler.range(Core.Wide{0, low}, Core.Wide{0, (low + low - 1 : U32)})
						zipf_candidate(shape, ranks, low, rank, retry)
				))

def zipf_loop(high: Nat, low: Nat, +plan: Zipf) -> Draw.Program(Core.Wide):
	match high low:
		case 0n 0n:
			Draw.reject(Core.Wide, 3)
		case 0n 1n+p:
			zipf_attempt(plan, x => zipf_loop(0n, p, plan))
		case 1n+h 0n:
			zipf_loop(h, 4294967295n, plan)
		case 1n+h 1n+p:
			zipf_attempt(plan, x => zipf_loop(1n+h, p, plan))

def zipf(plan: Zipf) -> Draw.Program(Core.Wide):
	match plan:
		case Zipf{+shape, +ranks, +masses}:
			Fixed.branch(Draw.Program(Core.Wide), U32.is_eq(ranks, 1),
				x => Draw.pure(Core.Wide, Core.Wide{0, 1}), x => zipf_loop(2097152n, 4294967295n, Zipf{shape, ranks, masses}))
