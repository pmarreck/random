//! WASI measurement adapter; all generation uses the public Rust library.
use randomr::{Drbg, Error, Fixed, beta, exponential, normal};
use std::io::{self, Write};
use std::process::ExitCode;
use std::time::Instant;

fn mix(hash: u32, word: u32) -> u32 {
	hash.rotate_left(5) ^ word
}

fn work(kind: u32, size: u32, repeats: u32, seed: u32, timed: bool) -> Result<(u32, u64), Error> {
	let mut material = [0_u8; 32];
	material[28..].copy_from_slice(&seed.to_be_bytes());
	let mut rng = Drbg::new(&material);
	let mut bytes = [0_u8; 8192];
	let mut hash = 0;
	let one = Fixed::from_i64(1);
	let rate = Fixed::from_i64(4);
	let shape = Fixed::from_i64(3);
	let start = timed.then(Instant::now);
	for _ in 0..repeats {
		if kind == 0 {
			let chunk = &mut bytes[..size as usize];
			rng.fill(chunk)?;
			for &byte in chunk.iter() {
				hash = mix(hash, u32::from(byte));
			}
			continue;
		}
		for _ in 0..size {
			let value = match kind {
				3 => normal(&mut rng, Fixed::ZERO, one)?,
				5 => exponential(&mut rng, rate)?,
				8 => beta(&mut rng, one, shape)?,
				_ => return Err(Error::InvalidArgument),
			};
			hash = mix(
				mix(
					mix(hash, value.m() as u32),
					((value.m() as u64) >> 32) as u32,
				),
				value.e() as u32,
			);
		}
	}
	if let Some(start) = start {
		let elapsed = start.elapsed().as_nanos();
		if elapsed == 0 || writeln!(io::stderr(), "{elapsed}").is_err() {
			return Err(Error::Numeric);
		}
	}
	Ok((hash, rng.position()))
}

fn main() -> ExitCode {
	let mut args = std::env::args_os().skip(1);
	let [Some(kind), Some(size), Some(repeats), Some(seed)] = core::array::from_fn(|_| {
		let arg = args.next()?;
		arg.to_str()
			.filter(|s| s.bytes().all(|c| c.is_ascii_digit()))
			.and_then(|s| s.parse::<u32>().ok())
	}) else {
		return ExitCode::from(2);
	};
	let timed = match args.next() {
		None => false,
		Some(flag) if flag == "--time" => true,
		_ => return ExitCode::from(2),
	};
	if args.next().is_some()
		|| !matches!(kind, 0 | 3 | 5 | 8)
		|| size > 8192
		|| !(1..=1_000_000).contains(&repeats)
	{
		return ExitCode::from(2);
	}
	if let Ok((hash, position)) = work(kind, size, repeats, seed, timed) {
		if writeln!(
			io::stdout(),
			"{{\"hash\":{hash},\"position\":\"{position}\"}}"
		)
		.is_ok()
		{
			return ExitCode::SUCCESS;
		}
	}
	ExitCode::FAILURE
}
