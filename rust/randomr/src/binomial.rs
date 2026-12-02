use crate::{ByteSource, Error, Fixed, distribution::beta};

/// Maximum number of supported Bernoulli trials in a binomial draw.
pub const MAX_BINOMIAL_TRIALS: u32 = 1 << 21;
const DIRECT_TRIALS: u32 = 24;

fn bernoulli(source: &mut impl ByteSource, mut p: Fixed) -> Result<bool, Error> {
	loop {
		let scaled = Fixed::from_parts(p.m(), p.e() + 32)?;
		let integral = scaled.to_i64_trunc();
		let word = i64::from(source.u32_be()?);
		if word != integral {
			return Ok(word < integral);
		}
		p = scaled.sub(Fixed::from_i64(integral))?;
		if p.is_zero() {
			return Ok(false);
		}
	}
}

/// Count successes in `0..=MAX_BINOMIAL_TRIALS` independent trials.
/// The probability is in `[0,1]`, with nonzero exponents at least `-1000000`.
/// Endpoints and zero trials do not read. Larger samples split at beta order
/// statistics, leaving a suffix of at most 24 exact-dyadic Bernoulli draws.
pub fn binomial(
	source: &mut impl ByteSource,
	trials: u32,
	probability: Fixed,
) -> Result<i64, Error> {
	let one = Fixed::from_i64(1);
	if trials > MAX_BINOMIAL_TRIALS
		|| !probability.is_valid()
		|| probability.m() < 0
		|| probability.cmp_value(one).is_gt()
	{
		return Err(Error::InvalidArgument);
	}
	if !probability.exponent_in(-1_000_000, 0) {
		return Err(Error::Numeric);
	}
	let (mut n, mut p) = (trials, probability);
	let mut offset = 0_i64;
	loop {
		if n == 0 || p.is_zero() {
			return Ok(offset);
		}
		if p == one {
			return Ok(offset + i64::from(n));
		}
		if n <= DIRECT_TRIALS {
			for _ in 0..n {
				offset += i64::from(bernoulli(source, p)?);
			}
			return Ok(offset);
		}
		let a = n / 2 + 1;
		let b = n + 1 - a;
		let pivot = beta(source, Fixed::from_i64(a.into()), Fixed::from_i64(b.into()))?;
		if p.cmp_value(pivot).is_lt() {
			n = a - 1;
			p = p.div(pivot)?;
		} else {
			n = b - 1;
			offset += i64::from(a);
			p = p.sub(pivot)?.div(one.sub(pivot)?)?;
		}
	}
}

#[cfg(test)]
mod tests {
	use super::*;

	#[test]
	fn endpoints_do_not_read_and_seeded_split_cost_matches() {
		let mut seed = [0; 32];
		seed[31] = 42;
		let mut source = crate::Drbg::new(&seed);
		for (p, want) in [(Fixed::ZERO, 0), (Fixed::from_i64(1), 625)] {
			assert_eq!(binomial(&mut source, 625, p), Ok(want));
			assert_eq!(source.position(), 0);
		}
		let p = Fixed::from_ratio(27, 100).unwrap();
		for want in [181, 157, 205, 161, 158] {
			assert_eq!(binomial(&mut source, 625, p), Ok(want));
		}
		assert_eq!(source.position(), 992);
	}
}
