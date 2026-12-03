use randomr::{ByteSource, Drbg, Error, normal_int, range};

fn seed() -> [u8; 32] {
	let mut seed = [0; 32];
	seed[31] = 42;
	seed
}

fn read_stream(source: &mut Drbg, out: &mut [u8]) {
	source.fill_exact(out).unwrap();
}

#[test]
fn official_vectors_distinguish_lengths_nuls_and_byte_order() {
	let mut output = [0; 96];
	let namespace = b"ab\0c";
	let mut source =
		Drbg::new_experimental_event(&seed(), namespace, &1_u128.to_be_bytes()).unwrap();
	let expected = concat!(
		"c312ce72b30b875049ee9977ef878c716dcecffcdf04abbaf968cba3e8cd848a726",
		"b0e7e6ee85b19e4d14a78050b5ac45bdedcbc15445492a201ca2dd2e6064f68ce",
		"62e9d0891acf6a6a87a63e3d771ba7d1fd3f0953d0b152ef5d7bbd92d35d",
	);
	read_stream(&mut source, &mut output[..13]);
	read_stream(&mut source, &mut output[13..]);
	assert_eq!(output.map(|byte| format!("{byte:02x}")).join(""), expected);
	source.seek(7).unwrap();
	let mut suffix = [0; 89];
	read_stream(&mut source, &mut suffix);
	assert_eq!(output[7..], suffix);
	source = Drbg::new_experimental_event(&seed(), namespace, &1_u128.to_le_bytes()).unwrap();
	read_stream(&mut source, &mut output);
	assert_eq!(
		output.map(|byte| format!("{byte:02x}")).join(""),
		concat!(
			"14353b36942b31f9cb9b55b878e6af9c99ee41b556dedf0e990a247b8da5c790a2",
			"f3df444562677d8b3b74c3960cdf088f9bf147c546fb9e3f778895c277218b283e",
			"b6fa86f27ed89a3d453bfdeeb3647126cbe1bddfabe3948d115e5c713091",
		)
	);

	let maximum: Vec<u8> = (0..255).collect();
	source = Drbg::new_experimental_event(&seed(), &maximum, &1_u128.to_be_bytes()).unwrap();
	read_stream(&mut source, &mut output);
	assert_eq!(
		output.map(|byte| format!("{byte:02x}")).join(""),
		concat!(
			"88821bad8493f08e46d33b5e07d62af9ebe67359f1d9128596560bbab283f7469",
			"ffb61b55160c9776739e305219e60cdf83567ebace3fa5bcce82c039ecfa8d118",
			"a095da1c56695cd75990ec0fc34c4873c56f3fe859d485803f3f09f8dc159f",
		)
	);
	for bad in [&[][..], &[0; 256][..]] {
		assert!(matches!(
			Drbg::new_experimental_event(&seed(), bad, &[0; 16]),
			Err(Error::InvalidArgument)
		));
	}
	assert_eq!(Drbg::new(&seed()).u64_be().unwrap(), 0x69dfe2e9b579cf6d);
}

fn run_event(id: u128, extra: bool) -> (i64, i64, u64) {
	let mut event =
		Drbg::new_experimental_event(&seed(), b"simulation/loot:v1", &id.to_be_bytes()).unwrap();
	if extra {
		for _ in 0..17 {
			normal_int(&mut event, -19, 19).unwrap();
		}
	}
	let roll = range(&mut event, 0, 2_147_483_648).unwrap();
	let jitter = normal_int(&mut event, -5, 17).unwrap();
	(roll, jitter, event.position())
}

#[test]
fn skipped_reordered_and_parallel_rejection_paths_are_event_local() {
	let sequential: Vec<_> = (0..32).map(|id| run_event(id, false)).collect();
	let workers: Vec<_> = (0..32)
		.rev()
		.filter(|&id| id != 9)
		.map(|id| std::thread::spawn(move || (id, run_event(id as u128, id == 7))))
		.collect();
	for worker in workers {
		let (id, result) = worker.join().unwrap();
		if id == 7 {
			assert!(result.2 > sequential[id].2);
		} else {
			assert_eq!(result, sequential[id]);
		}
	}
	assert!(
		sequential.iter().any(|entry| entry.2 > 12),
		"fixture must exercise rejection"
	);
}
