use alloc::vec;
use alloc::vec::Vec;
use core::cmp::Ordering;

use crate::{Error, Fixed};

const MAX_SAMPLES: usize = 4096;
const HEIGHT_MAX: i64 = u16::MAX as i64;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
/// Alternate distribution supported by the deterministic core.
#[non_exhaustive]
pub enum Distribution {
	/// Normal (Gaussian) density.
	Normal,
	/// Exponential density.
	Exponential,
	/// Poisson probability mass.
	Poisson,
	/// Geometric failures-before-success probability mass.
	Geometric,
	/// Log-normal density.
	LogNormal,
	/// Beta density.
	Beta,
	/// Gamma density.
	Gamma,
	/// Weibull density.
	Weibull,
	/// Pareto Type I density.
	Pareto,
	/// Finite Zipf probability mass.
	Zipf,
	/// Binomial success probability mass.
	Binomial,
	/// Cauchy density.
	Cauchy,
	/// Student-t density.
	StudentT,
	/// Mixed uniform and power-of-two boundary probability mass.
	EdgeBiased,
	/// Reciprocal weights over positive integer sizes.
	LogUniform,
}

#[derive(Clone, Debug, Eq, PartialEq)]
/// Integer-normalized samples suitable for frontend chart rendering.
pub struct Curve {
	/// Relative heights in the inclusive range `0..=u16::MAX`.
	pub heights: Vec<u16>,
	/// Left endpoint represented by the first height.
	pub x_min: Fixed,
	/// Right endpoint represented by the last height.
	pub x_max: Fixed,
}

impl Curve {
	/// Sample a normalized curve at `count` evenly spaced positions.
	///
	/// `first` and `second` are distribution-specific parameters in the same
	/// order as the matching sampler, except Student-t uses zero location.
	/// Binomial expects a fixed representation of its integer trial count.
	/// `count` must be in `2..=4096`.
	pub fn sample(
		distribution: Distribution,
		first: Fixed,
		second: Fixed,
		count: usize,
	) -> Result<Self, Error> {
		if !first.is_valid() || !second.is_valid() || !(2..=MAX_SAMPLES).contains(&count) {
			return Err(Error::InvalidArgument);
		}
		match distribution {
			Distribution::Normal => normal_curve(first, second, count),
			Distribution::Exponential => {
				require_positive(first, -1_000_000, 1_000_000)?;
				if !second.is_zero() {
					return Err(Error::InvalidArgument);
				}
				exponential_curve(first, count)
			}
			Distribution::Poisson => {
				require_positive(first, -1_000_000, 19)?;
				if !second.is_zero() {
					return Err(Error::InvalidArgument);
				}
				poisson_curve(first, count)
			}
			Distribution::LogNormal => log_normal_curve(first, second, count),
			Distribution::Geometric => {
				crate::Geometric::new(first)?;
				if !second.is_zero() {
					return Err(Error::InvalidArgument);
				}
				geometric_curve(first, count)
			}
			Distribution::Beta => beta_curve(first, second, count),
			Distribution::Gamma => gamma_curve(first, second, count),
			Distribution::Weibull => weibull_curve(first, second, count),
			Distribution::Pareto => pareto_curve(first, second, count),
			Distribution::Zipf => zipf_curve(first, second, count),
			Distribution::Binomial => binomial_curve(first, second, count),
			Distribution::Cauchy => student_t_curve(Fixed::from_i64(1), second, first, count),
			Distribution::StudentT => student_t_curve(first, second, Fixed::ZERO, count),
			Distribution::EdgeBiased | Distribution::LogUniform => {
				let (lo, hi) = (first.to_i64_trunc(), second.to_i64_trunc());
				if first != Fixed::from_i64(lo) || second != Fixed::from_i64(hi) {
					return Err(Error::InvalidArgument);
				}
				if distribution == Distribution::EdgeBiased {
					crate::EdgeBiased::new(lo, hi)?.curve(count)
				} else {
					crate::LogUniform::new(lo, hi)?.curve(count)
				}
			}
		}
	}
}

fn binomial_curve(trials: Fixed, p: Fixed, capacity: usize) -> Result<Curve, Error> {
	let n = trials.to_i64_trunc();
	let one = Fixed::from_i64(1);
	if !(0..=i64::from(crate::MAX_BINOMIAL_TRIALS)).contains(&n)
		|| trials != Fixed::from_i64(n)
		|| p.m() < 0
		|| p.cmp_value(one).is_gt()
	{
		return Err(Error::InvalidArgument);
	}
	if !p.exponent_in(-1_000_000, 0) {
		return Err(Error::Numeric);
	}
	if n == 0 || p.is_zero() || p == one {
		let x = if p == one { trials } else { Fixed::ZERO };
		return Ok(Curve {
			heights: vec![u16::MAX],
			x_min: x,
			x_max: x,
		});
	}
	let q = one.sub(p)?;
	let mode = n.min(Fixed::from_i64(n + 1).mul(p)?.to_i64_trunc());
	let radius = Fixed::from_i64(6)
		.mul(trials.mul(p)?.mul(q)?.sqrt()?)?
		.to_i64_trunc()
		+ 1;
	let (minimum, maximum) = (0.max(mode - radius), n.min(mode + radius));
	let count = capacity.min((maximum - minimum + 1) as usize);
	let odds = p.div(q)?;
	let mut probability = one;
	let mut current = mode;
	while current > minimum {
		probability = probability
			.mul(Fixed::from_i64(current).div(Fixed::from_i64(n - current + 1).mul(odds)?)?)?;
		current -= 1;
	}
	let denominator = count as i64 - 1;
	let mut heights = Vec::with_capacity(count);
	for index in 0..count as i64 {
		let target = minimum + (index * (maximum - minimum) + denominator / 2) / denominator;
		while current < target {
			current += 1;
			probability = if current == mode {
				one
			} else {
				probability.mul(
					Fixed::from_i64(n - current + 1)
						.mul(odds)?
						.div(Fixed::from_i64(current))?,
				)?
			};
		}
		heights.push(height(probability)?);
	}
	Ok(Curve {
		heights,
		x_min: Fixed::from_i64(minimum),
		x_max: Fixed::from_i64(maximum),
	})
}

fn student_t_curve(
	degrees: Fixed,
	scale: Fixed,
	location: Fixed,
	count: usize,
) -> Result<Curve, Error> {
	crate::distribution::check_student_parameters(degrees, scale, location)?;
	let (one, six) = (Fixed::from_i64(1), Fixed::from_i64(6));
	let radius = six.add(six.div(degrees)?)?;
	let power = degrees.add(one)?.div(Fixed::from_i64(2))?.neg();
	let spread = radius.mul(scale)?;
	let last = count as i64 - 1;
	let mut heights = Vec::with_capacity(count);
	for index in 0..count as i64 {
		let t = radius.mul(Fixed::from_i64(2 * index - last).div(Fixed::from_i64(last))?)?;
		let score = power.mul(one.add(t.mul(t)?.div(degrees)?)?.ln()?)?;
		heights.push(height(score.exp()?)?);
	}
	Ok(Curve {
		heights,
		x_min: location.sub(spread)?,
		x_max: location.add(spread)?,
	})
}

fn require_positive(value: Fixed, minimum: i32, maximum: i32) -> Result<(), Error> {
	if value.m() <= 0 {
		Err(Error::InvalidArgument)
	} else if !value.exponent_in(minimum, maximum) {
		Err(Error::Numeric)
	} else {
		Ok(())
	}
}

fn fraction(index: usize, denominator: usize) -> Result<Fixed, Error> {
	Fixed::from_i64(index as i64).div(Fixed::from_i64(denominator as i64))
}

fn height(relative: Fixed) -> Result<u16, Error> {
	if relative.m() <= 0 {
		return Ok(0);
	}
	if relative.cmp_value(Fixed::from_i64(1)) != Ordering::Less {
		return Ok(u16::MAX);
	}
	let value = relative.mul(Fixed::from_i64(HEIGHT_MAX))?.to_i64_trunc();
	Ok(value.clamp(0, HEIGHT_MAX) as u16)
}

fn relative(score: Fixed, maximum: Fixed) -> Result<Fixed, Error> {
	let difference = score.sub(maximum)?;
	if difference.m() >= 0 {
		return Ok(Fixed::from_i64(1));
	}
	if difference.cmp_value(Fixed::from_i64(-64)) == Ordering::Less {
		return Ok(Fixed::ZERO);
	}
	difference.exp()
}

fn normal_curve(mean: Fixed, stddev: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(stddev, -1_000_000, 1_000_000)?;
	if !mean.exponent_in(-1_000_000, 1_000_000) {
		return Err(Error::Numeric);
	}
	let four = Fixed::from_i64(4);
	let eight = Fixed::from_i64(8);
	let two = Fixed::from_i64(2);
	let spread = four.mul(stddev)?;
	let mut heights = vec![0; count];
	for (index, item) in heights.iter_mut().enumerate() {
		let z = eight.mul(fraction(index, count - 1)?)?.sub(four)?;
		let score = z.mul(z)?.div(two)?.neg();
		*item = height(score.exp()?)?;
	}
	Ok(Curve {
		heights,
		x_min: mean.sub(spread)?,
		x_max: mean.add(spread)?,
	})
}

fn exponential_curve(rate: Fixed, count: usize) -> Result<Curve, Error> {
	let six = Fixed::from_i64(6);
	let mut heights = vec![0; count];
	for (index, item) in heights.iter_mut().enumerate() {
		let score = six.mul(fraction(index, count - 1)?)?.neg();
		*item = height(score.exp()?)?;
	}
	Ok(Curve {
		heights,
		x_min: Fixed::ZERO,
		x_max: six.div(rate)?,
	})
}

fn poisson_curve(lambda: Fixed, capacity: usize) -> Result<Curve, Error> {
	let mode = lambda.to_i64_trunc();
	let radius = Fixed::from_i64(6)
		.mul(lambda.sqrt()?)?
		.to_i64_trunc()
		.checked_add(1)
		.ok_or(Error::Numeric)?;
	let minimum = 0.max(mode.checked_sub(radius).ok_or(Error::Numeric)?);
	let maximum = mode.checked_add(radius).ok_or(Error::Numeric)?;
	let integer_count = usize::try_from(maximum - minimum + 1).map_err(|_| Error::Numeric)?;
	let count = integer_count.min(capacity);
	if count < 2 {
		return Err(Error::Numeric);
	}
	let mut probability = Fixed::from_i64(1);
	let mut current = mode;
	while current > minimum {
		probability = probability.mul(Fixed::from_i64(current).div(lambda)?)?;
		current -= 1;
	}
	let span = u64::try_from(maximum - minimum).map_err(|_| Error::Numeric)?;
	let denominator = (count - 1) as u64;
	let mut heights = vec![0; count];
	for (index, item) in heights.iter_mut().enumerate() {
		let numerator = (index as u64)
			.checked_mul(span)
			.and_then(|value| value.checked_add(denominator / 2))
			.ok_or(Error::Numeric)?;
		let target =
			minimum + i64::try_from(numerator / denominator).map_err(|_| Error::Numeric)?;
		while current < target {
			current += 1;
			probability = probability.mul(lambda.div(Fixed::from_i64(current))?)?;
		}
		*item = height(probability)?;
	}
	Ok(Curve {
		heights,
		x_min: Fixed::from_i64(minimum),
		x_max: Fixed::from_i64(maximum),
	})
}

fn geometric_curve(p: Fixed, count: usize) -> Result<Curve, Error> {
	let one = Fixed::from_i64(1);
	let maximum = Fixed::from_i64(6).div(p)?;
	let log_survival = if p == one {
		Fixed::ZERO
	} else if p.e() < -4 {
		// Avoid cancellation: eight log1p terms leave exponent error
		// <6*p^8/(9*(1-p)) <1.66e-10 for p<1/16 and x<=6/p.
		let mut power = p;
		let mut sum = p;
		for n in 2..=8 {
			power = power.mul(p)?;
			sum = sum.add(power.div(Fixed::from_i64(n))?)?;
		}
		sum.neg()
	} else {
		one.sub(p)?.ln()?
	};
	let mut heights = vec![0; count];
	for (index, item) in heights.iter_mut().enumerate() {
		let x = maximum.mul(fraction(index, count - 1)?)?;
		let k = if x.e() < 0 {
			Fixed::ZERO
		} else if x.e() < 62 {
			Fixed::from_i64(x.m() >> (62 - x.e()))
		} else {
			x
		};
		*item = if p == one {
			if k.is_zero() { u16::MAX } else { 0 }
		} else {
			height(log_survival.mul(k)?.exp()?)?
		};
	}
	Ok(Curve {
		heights,
		x_min: Fixed::ZERO,
		x_max: maximum,
	})
}

fn log_normal_score(
	sigma_squared: Fixed,
	x_max_scaled: Fixed,
	index: usize,
	denominator: usize,
) -> Result<Fixed, Error> {
	let x = x_max_scaled.mul(fraction(index, denominator)?)?;
	let shifted = x.ln()?.add(sigma_squared)?;
	shifted
		.mul(shifted)?
		.div(Fixed::from_i64(2).mul(sigma_squared)?)
		.map(Fixed::neg)
}

fn log_normal_curve(mean: Fixed, stddev: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(stddev, -1_000_000, 23)?;
	if !mean.exponent_in(-1_000_000, 27) {
		return Err(Error::Numeric);
	}
	let span_unbounded = stddev.mul(Fixed::from_i64(13))?.div(Fixed::from_i64(8))?;
	let twenty = Fixed::from_i64(20);
	let span = if span_unbounded.cmp_value(twenty) == Ordering::Less {
		span_unbounded
	} else {
		twenty
	};
	let x_max_scaled = span.exp()?;
	let sigma_squared = stddev.mul(stddev)?;
	let mut maximum = log_normal_score(sigma_squared, x_max_scaled, 1, count - 1)?;
	for index in 2..count {
		let score = log_normal_score(sigma_squared, x_max_scaled, index, count - 1)?;
		if score.cmp_value(maximum) == Ordering::Greater {
			maximum = score;
		}
	}
	let mut heights = vec![0; count];
	for (index, item) in heights.iter_mut().enumerate().skip(1) {
		let score = log_normal_score(sigma_squared, x_max_scaled, index, count - 1)?;
		*item = height(relative(score, maximum)?)?;
	}
	Ok(Curve {
		heights,
		x_min: Fixed::ZERO,
		x_max: mean.add(span)?.exp()?,
	})
}

fn beta_score(
	alpha_minus_one: Fixed,
	beta_minus_one: Fixed,
	index: usize,
	count: usize,
) -> Result<Fixed, Error> {
	let numerator = Fixed::from_i64((index * 2 + 1) as i64);
	let denominator = Fixed::from_i64((count * 2) as i64);
	let x = numerator.div(denominator)?;
	let one_minus_x = Fixed::from_i64(1).sub(x)?;
	alpha_minus_one
		.mul(x.ln()?)?
		.add(beta_minus_one.mul(one_minus_x.ln()?)?)
}

fn beta_curve(alpha: Fixed, beta: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(alpha, -20, 20)?;
	require_positive(beta, -20, 20)?;
	let alpha_minus_one = alpha.sub(Fixed::from_i64(1))?;
	let beta_minus_one = beta.sub(Fixed::from_i64(1))?;
	let mut maximum = beta_score(alpha_minus_one, beta_minus_one, 0, count)?;
	for index in 1..count {
		let score = beta_score(alpha_minus_one, beta_minus_one, index, count)?;
		if score.cmp_value(maximum) == Ordering::Greater {
			maximum = score;
		}
	}
	let mut heights = Vec::with_capacity(count);
	for index in 0..count {
		let score = beta_score(alpha_minus_one, beta_minus_one, index, count)?;
		heights.push(height(relative(score, maximum)?)?);
	}
	Ok(Curve {
		heights,
		x_min: Fixed::ZERO,
		x_max: Fixed::from_i64(1),
	})
}

fn gamma_curve(shape: Fixed, rate: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(shape, -20, 20)?;
	require_positive(rate, -20, 20)?;
	let spread = Fixed::from_i64(6).mul(shape.sqrt()?)?;
	let start = shape.sub(spread)?;
	let minimum = if start.m() < 0 { Fixed::ZERO } else { start };
	let maximum = shape.add(spread)?;
	let span = maximum.sub(minimum)?;
	let power = shape.sub(Fixed::from_i64(1))?;
	let mut scores = Vec::with_capacity(count);
	for i in 0..count {
		let t = minimum.add(span.mul(fraction(2 * i + 1, 2 * count)?)?)?;
		scores.push(power.mul(t.ln()?)?.sub(t)?);
	}
	let peak = scores
		.iter()
		.copied()
		.max_by(|a, b| a.cmp_value(*b))
		.unwrap();
	let heights = scores
		.into_iter()
		.map(|score| height(relative(score, peak)?))
		.collect::<Result<Vec<_>, Error>>()?;
	Ok(Curve {
		heights,
		x_min: minimum.div(rate)?,
		x_max: maximum.div(rate)?,
	})
}

fn weibull_curve(shape: Fixed, scale: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(shape, -3, 20)?;
	require_positive(scale, -20, 20)?;
	let one = Fixed::from_i64(1);
	let (minimum, maximum) = if shape.cmp_value(one).is_lt() {
		(Fixed::ZERO, Fixed::from_i64(4))
	} else {
		let spread = Fixed::from_i64(6).div(shape)?;
		let start = one.sub(spread)?;
		(
			if start.m() < 0 { Fixed::ZERO } else { start },
			one.add(spread)?,
		)
	};
	let span = maximum.sub(minimum)?;
	let power = shape.sub(one)?;
	let mut scores = Vec::with_capacity(count);
	for i in 0..count {
		let t = minimum.add(span.mul(fraction(2 * i + 1, 2 * count)?)?)?;
		let logarithm = t.ln()?;
		scores.push(power.mul(logarithm)?.sub(shape.mul(logarithm)?.exp()?)?);
	}
	let peak = scores
		.iter()
		.copied()
		.max_by(|a, b| a.cmp_value(*b))
		.ok_or(Error::Numeric)?;
	let heights = scores
		.into_iter()
		.map(|score| height(relative(score, peak)?))
		.collect::<Result<Vec<_>, Error>>()?;
	Ok(Curve {
		heights,
		x_min: minimum.mul(scale)?,
		x_max: maximum.mul(scale)?,
	})
}

fn pareto_curve(shape: Fixed, scale: Fixed, count: usize) -> Result<Curve, Error> {
	require_positive(shape, 0, 20)?;
	require_positive(scale, -20, 20)?;
	let one = Fixed::from_i64(1);
	let end_ratio = Fixed::from_i64(100).ln()?.div(shape)?.exp()?;
	let spread = end_ratio.sub(one)?;
	let power = shape.add(one)?;
	let heights = (0..count)
		.map(|i| {
			let ratio = one.add(spread.mul(fraction(i, count - 1)?)?)?;
			height(power.mul(ratio.ln()?)?.neg().exp()?)
		})
		.collect::<Result<Vec<_>, Error>>()?;
	Ok(Curve {
		heights,
		x_min: scale,
		x_max: scale.mul(end_ratio)?,
	})
}

fn zipf_curve(shape: Fixed, ranks: Fixed, capacity: usize) -> Result<Curve, Error> {
	require_positive(shape, -3, 1)?;
	require_positive(ranks, 0, 20)?;
	let n = ranks.to_i64_trunc();
	if shape.cmp_value(Fixed::from_i64(2)).is_gt()
		|| n > i64::from(crate::Zipf::MAX_RANKS)
		|| ranks != Fixed::from_i64(n)
	{
		return Err(Error::InvalidArgument);
	}
	let count = (n as usize).min(capacity);
	let heights = if count == 1 {
		vec![u16::MAX]
	} else {
		let den = count - 1;
		(0..count)
			.map(|i| {
				let rank = 1 + (i as u64 * (n as u64 - 1) + den as u64 / 2) / den as u64;
				height(shape.mul(Fixed::from_i64(rank as i64).ln()?)?.neg().exp()?)
			})
			.collect::<Result<Vec<_>, Error>>()?
	};
	Ok(Curve {
		heights,
		x_min: Fixed::from_i64(1),
		x_max: ranks,
	})
}

#[cfg(test)]
mod tests {
	use super::*;

	#[test]
	fn normal_curve_has_frozen_symmetric_endpoints() {
		let curve =
			Curve::sample(Distribution::Normal, Fixed::ZERO, Fixed::from_i64(1), 64).unwrap();
		assert_eq!(curve.x_min, Fixed::from_i64(-4));
		assert_eq!(curve.x_max, Fixed::from_i64(4));
		assert_eq!(curve.heights.first(), curve.heights.last());
		assert_eq!(curve.heights.len(), 64);
	}

	#[test]
	fn curve_input_domains_are_typed() {
		assert_eq!(
			Curve::sample(Distribution::Beta, Fixed::ZERO, Fixed::from_i64(1), 64),
			Err(Error::InvalidArgument)
		);
		assert_eq!(
			Curve::sample(
				Distribution::Exponential,
				Fixed::from_i64(1),
				Fixed::ZERO,
				1,
			),
			Err(Error::InvalidArgument)
		);
	}
}
