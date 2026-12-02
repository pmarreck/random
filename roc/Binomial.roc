import Fixed
import Draw
import Sampler

Binomial :: [].{
	sample : I64, Fixed -> Draw(I64)
	sample = |trials, p| {
		(pm, pe) = p.parts()
		if trials < 0 or trials > 2097152 or !p.is_valid() or pm < 0 or p.compare(one) > 0 {
			Draw.fail(Invalid)
		} else if pe < -1000000 {
			Draw.fail(Numeric)
		} else {
			split(trials, p, 0)
		}
	}
}

one : Fixed
one = Fixed.from_int(1)

word : List(U8) -> I64
word = |bytes| {
	var $number = 0.I64
	for byte in bytes {
		$number = $number * 256 + byte.to_i64()
	}
	$number
}

bernoulli : Fixed -> Draw(Bool)
bernoulli = |p| {
	(pm, pe) = p.parts()
	Draw.from_try(Fixed.from_parts(pm, pe + 32)).and_then(|scaled| {
		digit = scaled.to_int_trunc()
		Draw.read(4).and_then(|bytes| {
			draw = word(bytes)
			if draw != digit return Draw.succeed(draw < digit)
			Draw.from_try(scaled.sub(Fixed.from_int(digit))).and_then(|rest|
				if rest.is_zero() Draw.succeed(Bool.False) else bernoulli(rest))
		})
	})
}

direct : I64, Fixed, I64 -> Draw(I64)
direct = |left, p, total| {
	if left == 0 return Draw.succeed(total)
	bernoulli(p).and_then(|success| direct(left - 1, p, if success total + 1 else total))
}

split : I64, Fixed, I64 -> Draw(I64)
split = |n, p, total| {
	if n == 0 or p.is_zero() return Draw.succeed(total)
	if p.is_eq(one) return Draw.succeed(total + n)
	if n <= 24 return direct(n, p, total)
	a = n / 2 + 1
	b = n + 1 - a
	Sampler.beta(Fixed.from_int(a), Fixed.from_int(b)).and_then(|pivot| {
		if p.compare(pivot) < 0 {
			Draw.from_try(p.div(pivot)).and_then(|q| split(a - 1, q, total))
		} else {
			match conditional(p, pivot) {
				Ok(q) => split(b - 1, q, total + a)
				Err(problem) => Draw.fail(problem)
			}
		}
	})
}

conditional : Fixed, Fixed -> Try(Fixed, [Invalid, Numeric, DivisionByZero])
conditional = |p, pivot| p.sub(pivot)?.div(one.sub(pivot)?)
