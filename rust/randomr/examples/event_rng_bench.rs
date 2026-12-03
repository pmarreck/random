//! Release-only experiment. None of the comparators are public RNG backends.
use randomr::{ByteSource, Drbg, Error, normal_int, range};
use std::{hint::black_box, time::Instant};

const SEED: [u8; 32] = [42; 32];
const NS: &[u8] = b"bench/event-addresses:v1";
const STRIDE: u64 = 16_384;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Backend {
	Sequential,
	SeekPacket,
	KeyedRequest,
	EventXof,
	Philox,
}

struct KeyedRequest {
	frame: [u8; 24],
	index: u64,
}

impl ByteSource for KeyedRequest {
	fn fill_exact(&mut self, out: &mut [u8]) -> Result<(), Error> {
		self.frame[16..].copy_from_slice(&self.index.to_be_bytes());
		self.index += 1;
		blake3::Hasher::new_keyed(&SEED)
			.update(&self.frame)
			.finalize_xof()
			.fill(out);
		Ok(())
	}
}

// Independently checked against Random123's Philox4x32-10 known-answer vectors.
fn philox(mut counter: [u32; 4], mut key: [u32; 2]) -> [u32; 4] {
	for _ in 0..10 {
		let x = u64::from(counter[0]) * 0xd2511f53;
		let y = u64::from(counter[2]) * 0xcd9e8d57;
		counter = [
			(y >> 32) as u32 ^ counter[1] ^ key[0],
			y as u32,
			(x >> 32) as u32 ^ counter[3] ^ key[1],
			x as u32,
		];
		key[0] = key[0].wrapping_add(0x9e3779b9);
		key[1] = key[1].wrapping_add(0xbb67ae85);
	}
	counter
}

struct Philox {
	id: u64,
	pos: u64,
	block: [u8; 16],
}

impl ByteSource for Philox {
	fn fill_exact(&mut self, out: &mut [u8]) -> Result<(), Error> {
		for target in out {
			let offset = (self.pos % 16) as usize;
			if offset == 0 {
				let counter = self.pos / 16;
				let words = philox(
					[
						counter as u32,
						(counter >> 32) as u32,
						self.id as u32,
						(self.id >> 32) as u32,
					],
					[0x2a2a2a2a; 2],
				);
				for (output, word) in self.block.chunks_exact_mut(4).zip(words) {
					output.copy_from_slice(&word.to_be_bytes());
				}
			}
			*target = self.block[offset];
			self.pos += 1;
		}
		Ok(())
	}
}

#[derive(Clone, Copy, Debug)]
enum Draw {
	Setup,
	Raw,
	Bounded,
	Normal,
}

struct Counted<'a, S> {
	source: &'a mut S,
	bytes: u64,
}

impl<S: ByteSource> ByteSource for Counted<'_, S> {
	fn fill_exact(&mut self, out: &mut [u8]) -> Result<(), Error> {
		self.source.fill_exact(out)?;
		self.bytes += out.len() as u64;
		Ok(())
	}
}

fn sample(source: &mut impl ByteSource, mode: Draw, draws: usize) -> (u64, u64) {
	let mut source = Counted { source, bytes: 0 };
	let mut digest = 0u64;
	for _ in 0..draws {
		let value = match mode {
			Draw::Setup => unreachable!(),
			Draw::Raw => source.u64_be().unwrap(),
			Draw::Bounded => range(&mut source, 0, 2_147_483_648).unwrap() as u64,
			Draw::Normal => normal_int(&mut source, -37, 29).unwrap() as u64,
		};
		digest = digest.rotate_left(11).wrapping_add(value);
	}
	(digest, source.bytes)
}

fn event(backend: Backend, sequential: &mut Drbg, id: u64, mode: Draw, draws: usize) -> (u64, u64) {
	let encoded = (id as u128).to_be_bytes();
	match backend {
		Backend::Sequential => sample(black_box(sequential), mode, draws),
		Backend::SeekPacket => {
			sequential.seek(id * STRIDE).unwrap();
			let result = sample(black_box(sequential), mode, draws);
			assert!(result.1 <= STRIDE, "seek packet overlaps the next event");
			result
		}
		Backend::KeyedRequest => {
			let mut source = KeyedRequest {
				frame: [0; 24],
				index: 0,
			};
			source.frame[..16].copy_from_slice(&encoded);
			sample(black_box(&mut source), mode, draws)
		}
		Backend::EventXof => {
			let mut source = Drbg::new_experimental_event(&SEED, NS, &encoded).unwrap();
			sample(black_box(&mut source), mode, draws)
		}
		Backend::Philox => {
			let mut source = Philox {
				id,
				pos: 0,
				block: [0; 16],
			};
			sample(black_box(&mut source), mode, draws)
		}
	}
}

const BACKENDS: [Backend; 5] = [
	Backend::Sequential,
	Backend::SeekPacket,
	Backend::KeyedRequest,
	Backend::EventXof,
	Backend::Philox,
];

fn controls() {
	assert_eq!(
		philox([0; 4], [0; 2]),
		[0x6627e8d5, 0xe169c58d, 0xbc57ac4c, 0x9b00dbd8]
	);
	assert_eq!(
		philox([u32::MAX; 4], [u32::MAX; 2]),
		[0x408f276d, 0x41c83b0e, 0xa20bc7c6, 0x6d5451fd]
	);
	assert_eq!(
		philox(
			[0x243f6a88, 0x85a308d3, 0x13198a2e, 0x03707344],
			[0xa4093822, 0x299f31d0]
		),
		[0xd16cfe09, 0x94fdcceb, 0x5001e420, 0x24126ea1],
	);
	for backend in BACKENDS {
		let mut state = Drbg::new(&SEED);
		let reference = event(backend, &mut state, 29, Draw::Normal, 64);
		let other = event(backend, &mut state, 1001, Draw::Normal, 48);
		assert_ne!(reference.0, other.0);
		let replay = event(backend, &mut state, 29, Draw::Normal, 64);
		assert_eq!(reference == replay, backend != Backend::Sequential);
		let (_, bytes) = event(backend, &mut state, 0, Draw::Bounded, 64);
		assert!(bytes > 64 * 4, "fixture must hit the rejection tail");
	}
}

fn run(backend: Backend, mode: Draw, draws: usize, ids: &[u64], lanes: usize) -> (u64, u64) {
	let batch = |ids: &[u64]| {
		let mut source = Drbg::new(&SEED);
		ids.iter().fold((0u64, 0u64), |(sum, bytes), &id| {
			let (digest, cursor) = event(backend, &mut source, black_box(id), mode, draws);
			(sum.wrapping_add(digest), bytes + cursor)
		})
	};
	if lanes == 1 {
		return batch(ids);
	}
	std::thread::scope(|scope| {
		let handles: Vec<_> = ids
			.chunks(ids.len().div_ceil(lanes))
			.map(|ids| scope.spawn(move || batch(ids)))
			.collect();
		handles
			.into_iter()
			.fold((0u64, 0u64), |(sum, bytes), worker| {
				let (digest, cursor) = worker.join().unwrap();
				(sum.wrapping_add(digest), bytes + cursor)
			})
	})
}

fn main() {
	controls();
	if std::env::args().nth(1).as_deref() == Some("--check") {
		println!(
			"Event benchmark controls passed: three independent Philox vectors, replay/skip, and rejection"
		);
		return;
	}
	if cfg!(debug_assertions) {
		panic!("benchmark requires an optimized build");
	}
	let n = 8192u64;
	let forward: Vec<_> = (0..n).collect();
	let sparse: Vec<_> = (0..n).map(|i| 71 * ((i * 3121) % n)).collect();
	let mut rollback = sparse.clone();
	rollback.extend(sparse[..1024].iter().rev());
	println!("backend\tschedule\tmode\tdraws\tlanes\tevents\tns/event\tbytes\tdigest");
	for (name, ids) in [
		("ordered", &forward),
		("sparse", &sparse),
		("rollback", &rollback),
	] {
		for (mode, draws) in [
			(Draw::Setup, 0),
			(Draw::Raw, 1),
			(Draw::Raw, 8),
			(Draw::Raw, 64),
			(Draw::Bounded, 1),
			(Draw::Bounded, 8),
			(Draw::Bounded, 64),
			(Draw::Normal, 1),
			(Draw::Normal, 8),
			(Draw::Normal, 64),
		] {
			for backend in BACKENDS {
				if backend == Backend::Sequential && name != "ordered" {
					continue;
				}
				let reference = run(backend, mode, draws, ids, 1);
				for lanes in [1, 4] {
					if backend == Backend::Sequential && lanes != 1 {
						continue;
					}
					let mut observations = [0.0; 5];
					for observation in &mut observations {
						let start = Instant::now();
						let result = black_box(run(backend, mode, draws, ids, lanes));
						*observation = start.elapsed().as_secs_f64() * 1e9 / ids.len() as f64;
						assert_eq!(result, reference);
					}
					observations.sort_by(f64::total_cmp);
					println!(
						"{backend:?}\t{name}\t{mode:?}\t{draws}\t{lanes}\t{}\t{:.2}\t{}\t{:016x}",
						ids.len(),
						observations[2],
						reference.1,
						reference.0
					);
				}
			}
		}
	}
}
