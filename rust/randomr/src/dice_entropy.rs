//! Exact nominal entropy accounting and a versioned physical-dice seed combiner.
use crate::Error;
use alloc::{vec, vec::Vec};
use zeroize::Zeroizing;

/// Maximum supported physical rolls in one bounded transcript.
pub const MAX_ROLLS: u32 = 4096;
const CONTEXT: &str = "random dice entropy 2026-08-06 v1";

#[repr(u8)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
/// Version-one domain tag and transcript-order policy.
pub enum Mode {
	/// Mix OS bytes with the recorded order.
	OsOrdered = 1,
	/// Mix OS bytes with the sorted roll multiset.
	OsSorted = 2,
	/// Use only the recorded rolls and require the 256-bit nominal floor.
	OnlyOrdered = 3,
	/// Use only the sorted multiset and require its lower 256-bit nominal floor.
	OnlySorted = 4,
}

impl Mode {
	/// Whether this mode explicitly forbids OS bytes.
	pub fn dice_only(self) -> bool {
		matches!(self, Self::OnlyOrdered | Self::OnlySorted)
	}
	/// Whether order is discarded before hashing and entropy accounting.
	pub fn sorted(self) -> bool {
		matches!(self, Self::OsSorted | Self::OnlySorted)
	}
}

fn valid_shape(rolls: u32, sides: u32) -> Result<(), Error> {
	if !(1..=MAX_ROLLS).contains(&rolls) || sides < 2 {
		return Err(Error::InvalidArgument);
	}
	Ok(())
}

/// Parse ASCII decimal `MdN` and return `(rolls, sides)`.
pub fn parse_shape(text: &str) -> Result<(u32, u32), Error> {
	let (rolls, sides) = text.split_once('d').ok_or(Error::InvalidArgument)?;
	if rolls.len() > 4
		|| sides.len() > 10
		|| !rolls
			.bytes()
			.chain(sides.bytes())
			.all(|byte| byte.is_ascii_digit())
	{
		return Err(Error::InvalidArgument);
	}
	let rolls = rolls.parse().map_err(|_| Error::InvalidArgument)?;
	let sides = sides.parse().map_err(|_| Error::InvalidArgument)?;
	valid_shape(rolls, sides)?;
	Ok((rolls, sides))
}

/// Parse exactly `rolls` ASCII-whitespace-separated faces, without I/O.
pub fn parse_transcript(text: &[u8], rolls: u32, sides: u32) -> Result<Zeroizing<Vec<u32>>, Error> {
	valid_shape(rolls, sides)?;
	if text.len() > rolls as usize * 11 + 4096 {
		return Err(Error::InvalidArgument);
	}
	let mut values = Zeroizing::new(Vec::with_capacity(rolls as usize));
	for token in text.split(|byte| matches!(byte, b' ' | b'\t' | b'\r' | b'\n' | 0x0b | 0x0c)) {
		if token.is_empty() {
			continue;
		}
		if values.len() == rolls as usize
			|| token.len() > 10
			|| !token.iter().all(u8::is_ascii_digit)
		{
			return Err(Error::InvalidArgument);
		}
		let value: u32 = core::str::from_utf8(token)
			.map_err(|_| Error::InvalidArgument)?
			.parse()
			.map_err(|_| Error::InvalidArgument)?;
		if value == 0 || value > sides {
			return Err(Error::InvalidArgument);
		}
		values.push(value);
	}
	if values.len() != rolls as usize {
		return Err(Error::InvalidArgument);
	}
	Ok(values)
}

fn multiply(words: &mut Vec<u32>, multiplier: u32) {
	let mut carry = 0u64;
	for limb in &mut *words {
		let product = u64::from(*limb) * u64::from(multiplier) + carry;
		*limb = product as u32;
		carry = product >> 32;
	}
	if carry != 0 {
		words.push(carry as u32);
	}
}

fn width(words: &[u32]) -> usize {
	words.len() * 32 - words.last().unwrap().leading_zeros() as usize
}

fn at_least_shifted(left: &[u32], right: &[u32], shift: usize) -> bool {
	let (digits, bits) = (shift / 32, shift % 32);
	let get = |index: Option<usize>| index.and_then(|i| right.get(i)).copied().unwrap_or(0);
	for (index, &word) in left.iter().enumerate().rev() {
		let low = get(index.checked_sub(digits)) << bits;
		let high = if bits == 0 {
			0
		} else {
			get(index.checked_sub(digits + 1)) >> (32 - bits)
		};
		let other = low | high;
		if word != other {
			return word > other;
		}
	}
	true
}

/// Floor of the ideal independent-dice min-entropy, not an estimate of the
/// quality of actual dice or human roll entry.
pub fn min_bits(rolls: u32, sides: u32, sorted: bool) -> Result<usize, Error> {
	valid_shape(rolls, sides)?;
	let mut numerator = vec![1];
	for _ in 0..rolls {
		multiply(&mut numerator, sides);
	}
	if !sorted {
		return Ok(width(&numerator) - 1);
	}
	let (q, r) = (rolls / sides, rolls % sides);
	for factor in 2..=q {
		for _ in 0..sides {
			multiply(&mut numerator, factor);
		}
	}
	if q != 0 {
		for _ in 0..r {
			multiply(&mut numerator, q + 1);
		}
	}
	let mut denominator = vec![1];
	for factor in 2..=rolls {
		multiply(&mut denominator, factor);
	}
	let shift = width(&numerator) - width(&denominator);
	Ok(shift - usize::from(!at_least_shifted(&numerator, &denominator, shift)))
}

/// Return a replay seed and its nominal dice-only entropy floor. Combined
/// modes must provide all 32 OS bytes; dice-only modes refuse below 256 bits.
pub fn derive(
	mode: Mode,
	sides: u32,
	values: &[u32],
	os: Option<&[u8; 32]>,
) -> Result<(Zeroizing<[u8; 32]>, usize), Error> {
	let rolls = u32::try_from(values.len()).map_err(|_| Error::InvalidArgument)?;
	valid_shape(rolls, sides)?;
	if mode.dice_only() == os.is_some() || values.iter().any(|&value| value == 0 || value > sides) {
		return Err(Error::InvalidArgument);
	}
	let bits = min_bits(rolls, sides, mode.sorted())?;
	if mode.dice_only() && bits < 256 {
		return Err(Error::InvalidArgument);
	}
	let mut state = Zeroizing::new(blake3::Hasher::new_derive_key(CONTEXT));
	state.update(&[mode as u8]);
	state.update(&rolls.to_be_bytes());
	state.update(&sides.to_be_bytes());
	if mode.sorted() {
		let mut ordered = Zeroizing::new(values.to_vec());
		ordered.sort_unstable();
		for &value in &*ordered {
			state.update(&value.to_be_bytes());
		}
	} else {
		for &value in values {
			state.update(&value.to_be_bytes());
		}
	}
	if let Some(bytes) = os {
		state.update(bytes);
	}
	let hash = Zeroizing::new(state.finalize());
	Ok((Zeroizing::new(*hash.as_bytes()), bits))
}
