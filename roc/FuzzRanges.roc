import Draw
import Fixed
import Sampler

FuzzRanges := [].{
	valid : I64, I64 -> Bool
	valid = |lo, hi| lo >= -9007199254740992 and hi <= 9007199254740992 and lo <= hi and hi - lo < 9007199254740992

	anchors : I64, I64 -> Try(List(I64), [Invalid])
	anchors = |lo, hi| {
		if !valid(lo, hi) return Err(Invalid)
		var $points = [lo]
		for i in 0.U64..<51 {
			center = 0 - 1.I64.shl_wrap((53 - i).to_u8_wrap())
			$points = add(add(add($points, lo, hi, center - 1), lo, hi, center), lo, hi, center + 1)
		}
		for i in 0.U64..<11 {
			$points = add($points, lo, hi, i.to_i64_wrap() - 5)
		}
		for i in 3.U64..<54 {
			center = 1.I64.shl_wrap(i.to_u8_wrap())
			$points = add(add(add($points, lo, hi, center - 1), lo, hi, center), lo, hi, center + 1)
		}
		Ok(add($points, lo, hi, hi))
	}

	edge : I64, I64, List(I64) -> Draw(I64)
	edge = |lo, hi, points| {
		if !valid(lo, hi) or points.is_empty() return Draw.fail(Invalid)
		if lo == hi return Draw.succeed(lo)
		Sampler.range(0, 1).and_then(|branch| {
			if branch != 0 return Sampler.range(lo, hi)
			Sampler.range(1, points.len().to_i64_wrap()).and_then(|index|
				match points.get((index - 1).to_u64_wrap()) {
					Ok(value) => Draw.succeed(value)
					Err(_) => Draw.fail(Invalid)
				})
		})
	}

	log_uniform : I64, I64 -> Draw(I64)
	log_uniform = |lo, hi| {
		if lo < 1 or !valid(lo, hi) return Draw.fail(Invalid)
		if lo == hi return Draw.succeed(lo)
		first = Fixed.from_int(lo).parts().1.to_i64()
		last = Fixed.from_int(hi).parts().1.to_i64()
		log_loop(lo, hi, first, last)
	}
}

add : List(I64), I64, I64, I64 -> List(I64)
add = |points, lo, hi, value| {
	if value < lo or value > hi or (points.last() ?? lo) == value points else points.append(value)
}

log_loop : I64, I64, I64, I64 -> Draw(I64)
log_loop = |lo, hi, first, last| {
	if last - first <= 1 {
		Sampler.range(lo, hi).and_then(|value| Sampler.range(1, value).and_then(|threshold|
			if threshold <= lo Draw.succeed(value) else log_loop(lo, hi, first, last)))
	} else {
		Sampler.range(first, last).and_then(|exponent| {
			base = 1.I64.shl_wrap(exponent.to_u8_wrap())
			Sampler.range(0, base - 1).and_then(|offset| {
				if offset < lo - base or offset > hi - base return log_loop(lo, hi, first, last)
				value = base + offset
				Sampler.range(1, value).and_then(|threshold|
					if threshold <= base Draw.succeed(value) else log_loop(lo, hi, first, last))
			})
		})
	}
}
