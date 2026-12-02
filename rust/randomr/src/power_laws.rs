use crate::{
	ByteSource, Error, Fixed,
	distribution::{range, uniform},
};

const MAX_RANKS: u32 = 1 << 20;
const GRID_POWER: i32 = 48;
const BLOCKS: usize = 21;

/// Draw a Pareto Type I variate using one four-byte word. The shape is in
/// `[1, 2^21)` and the lower bound (scale) is in `[2^-20, 2^21)`.
pub fn pareto(source: &mut impl ByteSource, shape: Fixed, scale: Fixed) -> Result<Fixed, Error> {
	if !shape.is_valid() || !scale.is_valid() || shape.m() <= 0 || scale.m() <= 0 {
		return Err(Error::InvalidArgument);
	}
	if !shape.exponent_in(0, 20) || !scale.exponent_in(-20, 20) {
		return Err(Error::Numeric);
	}
	let one = Fixed::from_i64(1);
	let draw = uniform(source)?;
	let u = if draw.is_zero() {
		Fixed::from_parts(one.m(), -32)?
	} else {
		draw
	};
	if shape == one {
		scale.div(u)
	} else {
		scale.mul(u.ln()?.neg().div(shape)?.exp()?)
	}
}

/// A prepared finite Zipf law on `1..=ranks`. Each aligned dyadic block has
/// an envelope of constant height and a precomputed, quantized mass.
#[derive(Clone, Debug)]
pub struct Zipf {
	shape: Fixed,
	ranks: u32,
	count: usize,
	ends: [i64; BLOCKS],
}

impl Zipf {
	/// Largest support size of the finite Zipf construction.
	pub const MAX_RANKS: u32 = MAX_RANKS;

	/// The exponent is in `[1/8, 2]`; ranks are in `[1, 2^20]`.
	pub fn new(shape: Fixed, ranks: u32) -> Result<Self, Error> {
		if !shape.is_valid() || shape.m() <= 0 || !(1..=MAX_RANKS).contains(&ranks) {
			return Err(Error::InvalidArgument);
		}
		if !shape.exponent_in(-3, 1) || shape.cmp_value(Fixed::from_i64(2)).is_gt() {
			return Err(Error::Numeric);
		}
		let count = ranks.ilog2() as usize + 1;
		let slope = Fixed::from_i64(1).sub(shape)?;
		let anchor = if slope.m() > 0 { count as i64 - 1 } else { 0 };
		let log_slope = slope.mul(Fixed::from_i64(2).ln()?)?;
		let mut total = 0_i64;
		let mut ends = [0; BLOCKS];
		for (block, end) in ends[..count].iter_mut().enumerate() {
			let mass = log_slope
				.mul(Fixed::from_i64(block as i64 - anchor))?
				.exp()?;
			total += Fixed::from_parts(mass.m(), mass.e() + GRID_POWER)?.to_i64_trunc();
			*end = total;
		}
		Ok(Self {
			shape,
			ranks,
			count,
			ends,
		})
	}

	/// Sample using the existing unbiased bounded-range and uniform-word
	/// constructions. Padding rejects before consuming the acceptance word.
	pub fn sample(&self, source: &mut impl ByteSource) -> Result<i64, Error> {
		if self.ranks == 1 {
			return Ok(1);
		}
		let ends = &self.ends[..self.count];
		let total = ends[self.count - 1];
		let one = Fixed::from_i64(1);
		loop {
			let ticket = range(source, 0, total - 1)?;
			let block = ends.partition_point(|&end| end <= ticket);
			let start = 1_i64 << block;
			let rank = range(source, start, start * 2 - 1)?;
			if rank > i64::from(self.ranks) {
				continue;
			}
			if rank == start {
				return Ok(rank);
			}
			let ratio = Fixed::from_i64(start).div(Fixed::from_i64(rank))?;
			let p = if self.shape == one {
				ratio
			} else {
				ratio.pow(self.shape)?
			};
			if uniform(source)?.cmp_value(p).is_lt() {
				return Ok(rank);
			}
		}
	}
}

#[cfg(test)]
mod tests {
	use super::*;

	#[test]
	fn portable_power_law_vectors_include_rejections_and_cursor() {
		let mut seed = [0; 32];
		seed[31] = 42;
		let mut source = crate::Drbg::new(&seed);
		let sample = pareto(
			&mut source,
			Fixed::from_ratio(3, 2).unwrap(),
			Fixed::from_i64(3),
		)
		.unwrap();
		assert_eq!(sample.parts(), (6_230_935_223_618_359_923, 2));
		assert_eq!(source.position(), 4);
		let mut source = crate::Drbg::new(&seed);
		let plan = Zipf::new(Fixed::from_ratio(7, 8).unwrap(), MAX_RANKS).unwrap();
		for (rank, position) in [
			(225_713, 16),
			(352, 44),
			(157_948, 60),
			(250, 108),
			(70_857, 140),
		] {
			assert_eq!(plan.sample(&mut source), Ok(rank));
			assert_eq!(source.position(), position);
		}
	}
}
