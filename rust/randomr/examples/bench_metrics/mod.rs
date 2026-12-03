//! OS accounting for checked benchmark adapters, never linked into the RNG.

#[cfg(unix)]
mod platform {
	fn clock(kind: libc::clockid_t) -> u64 {
		let mut stamp = libc::timespec {
			tv_sec: 0,
			tv_nsec: 0,
		};
		// SAFETY: stamp is a writable timespec and callers supply supported clock IDs.
		assert_eq!(
			unsafe { libc::clock_gettime(kind, &mut stamp) },
			0,
			"clock failed"
		);
		assert!(stamp.tv_sec >= 0 && (0..1_000_000_000).contains(&stamp.tv_nsec));
		u64::try_from(stamp.tv_sec)
			.unwrap()
			.checked_mul(1_000_000_000)
			.unwrap()
			.checked_add(u64::try_from(stamp.tv_nsec).unwrap())
			.unwrap()
	}

	pub fn wall_ns() -> u64 {
		clock(libc::CLOCK_MONOTONIC)
	}

	pub fn cpu_ns() -> u64 {
		clock(libc::CLOCK_PROCESS_CPUTIME_ID)
	}

	pub const CLOCK: &str = "checked clock_gettime process CPU and monotonic";
	pub const RSS_METHOD: &str =
		"Linux /proc/self/status VmHWM; supplemental approximate post-exec high water";

	pub fn peak_rss_bytes() -> u64 {
		let status =
			std::fs::read_to_string("/proc/self/status").expect("Linux post-exec RSS required");
		let mut fields = status
			.lines()
			.find_map(|line| line.strip_prefix("VmHWM:"))
			.unwrap()
			.split_whitespace();
		let rss_kib: u64 = fields.next().unwrap().parse().unwrap();
		assert_eq!(fields.next(), Some("kB"));
		rss_kib.checked_mul(1024).unwrap()
	}
}

#[cfg(windows)]
mod platform {
	use std::{ffi::c_void, sync::OnceLock, time::Instant};

	#[repr(C)]
	struct ProcessMemoryCounters {
		cb: u32,
		page_fault_count: u32,
		peak_working_set_size: usize,
		remaining_counters: [usize; 7],
	}

	// FILETIME is two consecutive DWORDs, low then high. A current-process
	// pseudo-handle is borrowed and does not need to be closed.
	#[link(name = "kernel32")]
	unsafe extern "system" {
		fn GetCurrentProcess() -> *mut c_void;
		fn GetProcessTimes(
			process: *mut c_void,
			creation: *mut [u32; 2],
			exit: *mut [u32; 2],
			kernel: *mut [u32; 2],
			user: *mut [u32; 2],
		) -> i32;
		fn K32GetProcessMemoryInfo(
			process: *mut c_void,
			counters: *mut ProcessMemoryCounters,
			size: u32,
		) -> i32;
	}

	pub fn wall_ns() -> u64 {
		static ORIGIN: OnceLock<Instant> = OnceLock::new();
		u64::try_from(ORIGIN.get_or_init(Instant::now).elapsed().as_nanos()).unwrap()
	}

	pub fn cpu_ns() -> u64 {
		let (mut creation, mut exit, mut kernel, mut user) = ([0; 2], [0; 2], [0; 2], [0; 2]);
		// SAFETY: the handle describes this process; all four outputs are distinct,
		// aligned, writable FILETIME-sized buffers valid for the duration of the call.
		let ok = unsafe {
			GetProcessTimes(
				GetCurrentProcess(),
				&mut creation,
				&mut exit,
				&mut kernel,
				&mut user,
			)
		};
		assert_ne!(
			ok,
			0,
			"GetProcessTimes failed: {}",
			std::io::Error::last_os_error()
		);
		let ticks = |[low, high]: [u32; 2]| (u64::from(high) << 32) | u64::from(low);
		ticks(kernel)
			.checked_add(ticks(user))
			.unwrap()
			.checked_mul(100)
			.unwrap()
	}

	pub const CLOCK: &str = "checked GetProcessTimes process CPU and monotonic Instant";
	pub const RSS_METHOD: &str = "Windows K32GetProcessMemoryInfo peak working set; supplemental approximate post-exec high water";

	pub fn peak_rss_bytes() -> u64 {
		let size = u32::try_from(std::mem::size_of::<ProcessMemoryCounters>()).unwrap();
		let mut counters = ProcessMemoryCounters {
			cb: size,
			page_fault_count: 0,
			peak_working_set_size: 0,
			remaining_counters: [0; 7],
		};
		// SAFETY: the writable C-layout structure has the exact declared byte size
		// and the borrowed process handle is valid for the duration of the call.
		let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, size) };
		assert_ne!(
			ok,
			0,
			"K32GetProcessMemoryInfo failed: {}",
			std::io::Error::last_os_error()
		);
		u64::try_from(counters.peak_working_set_size).unwrap()
	}
}

pub use platform::{cpu_ns, wall_ns};
// The two adapters use different subsets of the measurement metadata.
#[allow(unused_imports)]
pub use platform::{CLOCK, RSS_METHOD, peak_rss_bytes};
