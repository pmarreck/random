use alloc::vec;

use crate::{ByteSource, Curve, Error, Fixed, MAX_EXACT_INTEGER, range};

pub(crate) fn valid_bounds(lo: i64, hi: i64) -> bool {
	lo >= -MAX_EXACT_INTEGER && hi <= MAX_EXACT_INTEGER && lo <= hi && hi - lo < MAX_EXACT_INTEGER
}

/// Prepared half-uniform, half-edge integer draw.
#[derive(Clone, Debug)]
pub struct EdgeBiased {
	lo: i64,
	hi: i64,
	anchors: [i64; 320],
	count: usize,
}

impl EdgeBiased {
	/// Prepare an exact inclusive signed interval, at most 2^53 values.
	pub fn new(lo: i64, hi: i64) -> Result<Self, Error> {
		if !valid_bounds(lo, hi) {
			return Err(Error::InvalidArgument);
		}
		let mut plan = Self {
			lo,
			hi,
			anchors: [0; 320],
			count: 0,
		};
		plan.add(lo);
		for exponent in (3..=53).rev() {
			let center = -(1_i64 << exponent);
			for x in center - 1..=center + 1 {
				plan.add(x);
			}
		}
		for x in -5..=5 {
			plan.add(x);
		}
		for exponent in 3..=53 {
			let center = 1_i64 << exponent;
			for x in center - 1..=center + 1 {
				plan.add(x);
			}
		}
		plan.add(hi);
		Ok(plan)
	}

	fn add(&mut self, value: i64) {
		if value < self.lo || value > self.hi || self.anchors().last() == Some(&value) {
			return;
		}
		self.anchors[self.count] = value;
		self.count += 1;
	}

	/// Sorted, distinct endpoints, zero, signed powers of two and neighbors.
	pub fn anchors(&self) -> &[i64] {
		&self.anchors[..self.count]
	}

	/// Select the anchor branch with probability one half. A singleton is free.
	pub fn sample(&self, source: &mut impl ByteSource) -> Result<i64, Error> {
		if self.lo == self.hi {
			return Ok(self.lo);
		}
		if range(source, 0, 1)? == 0 {
			let index = range(source, 1, self.count as i64)? as usize;
			Ok(self.anchors[index - 1])
		} else {
			range(source, self.lo, self.hi)
		}
	}

	pub(crate) fn curve(&self, capacity: usize) -> Result<Curve, Error> {
		let span = self.hi - self.lo;
		let count = capacity.min((span + 1).try_into().unwrap_or(usize::MAX));
		let n = self.count as i64;
		let baseline = if count == 1 {
			u16::MAX
		} else {
			height(Fixed::from_i64(n).div(Fixed::from_i64(span + 1 + n))?)?
		};
		let mut heights = vec![baseline; count];
		let mut i = 0;
		for &anchor in self.anchors() {
			while i + 1 < count {
				let left = grid_offset(i, count - 1, span);
				let right = grid_offset(i + 1, count - 1, span);
				if 2 * (anchor - self.lo - left) <= right - left {
					break;
				}
				i += 1;
			}
			heights[i] = u16::MAX;
		}
		Ok(Curve {
			heights,
			x_min: Fixed::from_i64(self.lo),
			x_max: Fixed::from_i64(self.hi),
		})
	}
}

/// A positive integer interval with reciprocal ideal weights 1/k.
#[derive(Clone, Copy, Debug)]
pub struct LogUniform {
	lo: i64,
	hi: i64,
	first: u32,
	last: u32,
}

impl LogUniform {
	/// Prepare inclusive endpoints in 1..=2^53.
	pub fn new(lo: i64, hi: i64) -> Result<Self, Error> {
		if lo <= 0 || !valid_bounds(lo, hi) {
			return Err(Error::InvalidArgument);
		}
		Ok(Self {
			lo,
			hi,
			first: (lo as u64).ilog2(),
			last: (hi as u64).ilog2(),
		})
	}

	/// Draw with integer rejection. Narrow intervals propose only within their
	/// bounds; wide intervals use dyadic blocks. A singleton is free.
	pub fn sample(self, source: &mut impl ByteSource) -> Result<i64, Error> {
		if self.lo == self.hi {
			return Ok(self.lo);
		}
		if self.last - self.first <= 1 {
			loop {
				let value = range(source, self.lo, self.hi)?;
				if range(source, 1, value)? <= self.lo {
					return Ok(value);
				}
			}
		}
		loop {
			let exponent = range(source, i64::from(self.first), i64::from(self.last))?;
			let base = 1_i64 << exponent;
			let offset = range(source, 0, base - 1)?;
			if offset < self.lo - base || offset > self.hi - base {
				continue;
			}
			let value = base + offset;
			if range(source, 1, value)? <= base {
				return Ok(value);
			}
		}
	}

	pub(crate) fn curve(self, capacity: usize) -> Result<Curve, Error> {
		let span = self.hi - self.lo;
		let count = capacity.min((span + 1).try_into().unwrap_or(usize::MAX));
		let first = Fixed::from_i64(self.lo);
		let mut heights = vec![u16::MAX; count];
		for (i, item) in heights[1..].iter_mut().enumerate() {
			*item = height(first.div(Fixed::from_i64(
				self.lo + grid_offset(i + 1, count - 1, span),
			))?)?;
		}
		Ok(Curve {
			heights,
			x_min: first,
			x_max: Fixed::from_i64(self.hi),
		})
	}
}

fn grid_offset(index: usize, denominator: usize, span: i64) -> i64 {
	let (i, d) = (index as i64, denominator as i64);
	i * (span / d) + (i * (span % d) + d / 2) / d
}

fn height(relative: Fixed) -> Result<u16, Error> {
	Ok(relative
		.mul(Fixed::from_i64(i64::from(u16::MAX)))?
		.to_i64_trunc() as u16)
}
