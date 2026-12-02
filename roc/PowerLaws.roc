import Fixed
import Draw
import Sampler

PowerLaws :: {
	shape: Fixed,
	ranks: I64,
	blocks: List({ low: I64, cumulative: I64 }),
	total: I64,
}.{
	pareto : Fixed, Fixed -> Draw(Fixed)
	pareto = |shape, scale| {
		(_, se) = shape.parts()
		(_, te) = scale.parts()
		if !positive(shape) or !positive(scale) {
			Draw.fail(Invalid)
		} else if se < 0 or se > 20 or te < -20 or te > 20 {
			Draw.fail(Numeric)
		} else {
			Sampler.uniform().and_then(|draw| Draw.from_try(pareto_value(shape, scale, draw)))
		}
	}

	zipf_prepare : Fixed, I64 -> Try(PowerLaws, [Invalid, Numeric, DivisionByZero])
	zipf_prepare = |shape, ranks| {
		if !positive(shape) or ranks < 1 or ranks > 1048576 return Err(Invalid)
		(_, e) = shape.parts()
		if e < -3 or shape.compare(Fixed.from_int(2)) > 0 return Err(Numeric)
		var $top = 1
		var $last = 0
		while $top * 2 <= ranks {
			$top = $top * 2
			$last = $last + 1
		}
		slope = one.sub(shape)?
		anchor = if slope.parts().0 > 0 $last else 0
		log_slope = slope.mul(Fixed.from_int(2).ln()?)?
		var $total = 0
		var $blocks = []
		var $low = 1
		for b in 0..=$last {
			mass = log_slope.mul(Fixed.from_int(b - anchor))?.exp()?
			(mm, me) = mass.parts()
			grid = Fixed.from_parts(mm, me + 48)?
			$total = $total + grid.to_int_trunc()
			$blocks = $blocks.append({ low: $low, cumulative: $total })
			$low = $low * 2
		}
		Ok({ shape: shape, ranks: ranks, blocks: $blocks, total: $total })
	}

	zipf : PowerLaws -> Draw(I64)
	zipf = |plan| if plan.ranks == 1 Draw.succeed(1) else zipf_loop(plan)

	zipf_ends : PowerLaws -> List(I64)
	zipf_ends = |plan| plan.blocks.map(|block| block.cumulative)

	zipf_from_ends : Fixed, I64, List(I64) -> Try(PowerLaws, [Invalid])
	zipf_from_ends = |shape, ranks, ends| {
		if !positive(shape) or ranks < 1 or ranks > 1048576 return Err(Invalid)
		(_, e) = shape.parts()
		if e < -3 or shape.compare(Fixed.from_int(2)) > 0 return Err(Invalid)
		var $low = 1
		var $previous = 0
		var $blocks = []
		for cumulative in ends {
			if $low > ranks or cumulative <= $previous or cumulative - $previous > 281474976710656 return Err(Invalid)
			$blocks = $blocks.append({ low: $low, cumulative: cumulative })
			$low = $low * 2
			$previous = cumulative
		}
		if $low <= ranks return Err(Invalid)
		Ok({ shape: shape, ranks: ranks, blocks: $blocks, total: $previous })
	}
}

one : Fixed
one = Fixed.from_int(1)

positive : Fixed -> Bool
positive = |x| x.is_valid() and x.parts().0 > 0

pareto_value : Fixed, Fixed, Fixed -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
pareto_value = |shape, scale, draw| {
	u = if draw.is_zero() Fixed.from_parts(one.parts().0, -32)? else draw
	if shape.is_eq(one) {
		scale.div(u)
	} else {
		factor = u.ln()?.neg().div(shape)?.exp()?
		scale.mul(factor)
	}
}

find_block : I64, List({ low: I64, cumulative: I64 }) -> I64
find_block = |ticket, blocks| {
	for block in blocks {
		if ticket < block.cumulative return block.low
	}
	0
}

zipf_probability : Fixed, I64, I64 -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
zipf_probability = |shape, start, rank| {
	ratio = Fixed.from_int(start).div(Fixed.from_int(rank))?
	if shape.is_eq(one) Ok(ratio) else ratio.pow(shape)
}

zipf_loop : PowerLaws -> Draw(I64)
zipf_loop = |plan| Sampler.range(0, plan.total - 1).and_then(|ticket| {
	low = find_block(ticket, plan.blocks)
	if low == 0 return Draw.fail(Numeric)
	Sampler.range(low, low * 2 - 1).and_then(|rank| {
		if rank > plan.ranks {
			zipf_loop(plan)
		} else if rank == low {
			Draw.succeed(rank)
		} else {
			match zipf_probability(plan.shape, low, rank) {
				Err(problem) => Draw.fail(problem)
				Ok(p) => Sampler.uniform().and_then(|u|
					if u.compare(p) < 0 Draw.succeed(rank) else zipf_loop(plan))
			}
		}
	})
})
