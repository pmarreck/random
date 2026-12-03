//! Dice options and terminal/file I/O. The library owns validation and KDF.
use std::fs::File;
use std::io::{Read, Write};
use std::path::PathBuf;

use randomr::dice_entropy::{Mode, parse_shape};
use zeroize::Zeroizing;

#[derive(Debug, Default)]
pub struct DiceOptions {
	pub shape: Option<(u32, u32)>,
	pub only: bool,
	pub unordered: bool,
	pub path: Option<PathBuf>,
}

impl DiceOptions {
	pub fn set_shape(&mut self, text: &str, only: bool) -> Result<(), String> {
		if self.shape.is_some() {
			return Err("specify one dice mode".to_owned());
		}
		self.shape = Some(
			parse_shape(text)
				.map_err(|_| "dice shape must be MdN (1..4096 rolls, 2..4294967295 sides)")?,
		);
		self.only = only;
		Ok(())
	}

	pub fn set_path(&mut self, text: &str) -> Result<(), String> {
		if text.is_empty() || text == "-" || self.path.is_some() {
			return Err("--dice-source requires one explicit file path".to_owned());
		}
		self.path = Some(PathBuf::from(text));
		Ok(())
	}

	pub fn mode(&self) -> Mode {
		match (self.only, self.unordered) {
			(false, false) => Mode::OsOrdered,
			(false, true) => Mode::OsSorted,
			(true, false) => Mode::OnlyOrdered,
			(true, true) => Mode::OnlySorted,
		}
	}

	pub fn read(&self, rolls: u32, sides: u32) -> Result<Zeroizing<Vec<u8>>, String> {
		let limit = rolls as usize * 11 + 4096;
		let mut text = Zeroizing::new(Vec::with_capacity(limit + 1));
		if let Some(path) = &self.path {
			File::open(path)
				.map_err(|_| "could not open dice source")?
				.take(limit as u64 + 1)
				.read_to_end(&mut text)
				.map_err(|_| "could not read dice source")?;
			if text.len() > limit {
				return Err("dice transcript exceeds the byte limit".to_owned());
			}
			return Ok(text);
		}

		let (terminal_in, terminal_out) = if cfg!(windows) {
			("CONIN$", "CONOUT$")
		} else {
			("/dev/tty", "/dev/tty")
		};
		let mut input = File::open(terminal_in)
			.map_err(|_| "dice entry requires a controlling terminal or --dice-source")?;
		let mut output = File::options()
			.write(true)
			.open(terminal_out)
			.map_err(|_| "could not open controlling terminal for dice prompts")?;
		write!(output,
			"Enter exactly {rolls} rolls of d{sides}, separated by spaces or lines. Finish with a blank line.\n\
			Before rolling, fix a sequential or color/position order and a cocked/off-table reroll rule. Never selectively reroll.\n\
			Your terminal may echo faces; use an unlogged terminal.\n"
		).map_err(|_| "could not write dice prompt")?;
		output.flush().map_err(|_| "could not write dice prompt")?;
		let mut blank = true;
		let mut byte = Zeroizing::new([0]);
		while text.len() <= limit {
			input
				.read_exact(&mut *byte)
				.map_err(|_| "dice entry requires a final blank line")?;
			if byte[0] == b'\n' && blank {
				return Ok(text);
			}
			text.push(byte[0]);
			if byte[0] == b'\n' {
				blank = true;
			} else if !matches!(byte[0], b' ' | b'\t' | b'\r') {
				blank = false;
			}
		}
		Err("dice transcript exceeds the byte limit".to_owned())
	}
}
