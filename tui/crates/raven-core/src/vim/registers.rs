//! Registers, as vim keeps them: `"0` for yanks, `"1`–`"9` shifting on deletes that span lines,
//! `"-` for small deletes, `"a`–`"z` (upper case appends), `"_` the black hole, `"/` the last
//! search, and the unnamed register pointing at whichever was written last.
//!
//! The unnamed register **is the system clipboard** (plan §1.3, `clipboard=unnamedplus`): every
//! write that vim would make the unnamed register's goes to the injected [`Clipboard`] too, and
//! a put without a register reads the clipboard. Text that came from elsewhere is charwise
//! unless it ends in a line break (then linewise), as vim treats the `+` register. `"+` and `"*`
//! name the clipboard directly.

/// How a register's text goes back in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RegKind {
    Char,
    Line,
    /// Blockwise, with the block's width in columns.
    Block(usize),
}

impl RegKind {
    /// Vim's `getregtype()`: `v`, `V`, `b<width>` (for `^V<width>`).
    pub fn vim_type(self) -> String {
        match self {
            RegKind::Char => "v".into(),
            RegKind::Line => "V".into(),
            RegKind::Block(w) => format!("b{w}"),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Register {
    /// For a linewise register: the lines, each ending in `\n`. Blockwise: rows joined by `\n`.
    pub text: String,
    pub kind: RegKind,
}

impl Register {
    pub fn new(text: impl Into<String>, kind: RegKind) -> Self {
        Self { text: text.into(), kind }
    }
}

/// The system clipboard, supplied by the host (OSC 52 / arboard in the terminal app).
pub trait Clipboard {
    fn get(&mut self) -> Option<String>;
    fn set(&mut self, text: &str);
}

/// A clipboard that is just a string: tests, the golden, and hosts without a system clipboard.
#[derive(Clone, Debug, Default)]
pub struct MemoryClipboard(pub Option<String>);

impl Clipboard for MemoryClipboard {
    fn get(&mut self) -> Option<String> {
        self.0.clone()
    }
    fn set(&mut self, text: &str) {
        self.0 = Some(text.to_owned());
    }
}

/// Slot of a register name in the table: `0`–`9`, `a`–`z` at 10–35, `-` at 36.
fn slot(name: char) -> Option<usize> {
    match name {
        '0'..='9' => Some(name as usize - '0' as usize),
        'a'..='z' => Some(10 + name as usize - 'a' as usize),
        'A'..='Z' => Some(10 + name as usize - 'A' as usize),
        '-' => Some(36),
        _ => None,
    }
}

const SLOTS: usize = 37;

pub struct Registers {
    slots: Vec<Option<Register>>,
    /// The register the unnamed one points at (vim's `y_previous`).
    previous: Option<usize>,
    pub(crate) search: Option<String>,
    /// The last inserted text (`".`).
    pub(crate) inserted: Option<String>,
    /// The last command line (`":`).
    pub(crate) command: Option<String>,
    clipboard: Box<dyn Clipboard>,
    /// What raven last put on the clipboard and how; a clipboard still holding this text gets
    /// its kind back on a put.
    clip_written: Option<Register>,
}

impl Registers {
    pub fn new(clipboard: Box<dyn Clipboard>) -> Self {
        Self {
            slots: vec![None; SLOTS],
            previous: None,
            search: None,
            inserted: None,
            command: None,
            clipboard,
            clip_written: None,
        }
    }

    #[cfg(test)]
    pub fn clipboard_mut(&mut self) -> &mut dyn Clipboard {
        self.clipboard.as_mut()
    }

    fn write_clipboard(&mut self, reg: &Register) {
        self.clipboard.set(&reg.text);
        self.clip_written = Some(reg.clone());
    }

    fn read_clipboard(&mut self) -> Option<Register> {
        let text = self.clipboard.get()?;
        if let Some(written) = &self.clip_written
            && written.text == text
        {
            return Some(written.clone());
        }
        let kind = if text.ends_with('\n') { RegKind::Line } else { RegKind::Char };
        Some(Register { text, kind })
    }

    /// Stores into `slot`, appending for an upper-case name, and makes it the unnamed register.
    fn store(&mut self, slot: usize, reg: Register, append: bool, previous: bool) {
        let value = match (&self.slots[slot], append) {
            (Some(old), true) => append_register(old, reg),
            _ => reg,
        };
        self.slots[slot] = Some(value);
        if previous {
            self.previous = Some(slot);
            let reg = self.slots[slot].clone().expect("stored");
            self.write_clipboard(&reg);
        }
    }

    /// A yank: into `name`, or `"0` without one.
    pub fn yank(&mut self, name: Option<char>, reg: Register) {
        match name {
            Some('_') => {}
            Some('+' | '*') => {
                self.write_clipboard(&reg);
            }
            Some(n) => {
                if let Some(s) = slot(n) {
                    self.store(s, reg, n.is_ascii_uppercase(), true);
                } else {
                    self.store(0, reg, false, true);
                }
            }
            None => self.store(0, reg, false, true),
        }
    }

    /// A delete or change, vim's `op_delete` rules: the named register if any; `"1` (shifting
    /// `"1`–`"8` down) when the text spans lines or `reg_one` (the motions `% ( ) \` / ? n N { }`);
    /// `"-` when it is within one line and no register was named.
    pub fn delete(&mut self, name: Option<char>, reg: Register, multiline: bool, reg_one: bool) {
        if name == Some('_') {
            return;
        }
        // A named register gets the text and so does "1 (vim 9.1 shifts the numbered registers
        // for every delete into a named register, small ones included).
        let named = matches!(name, Some(n) if n != '+' && n != '*');
        if let Some(n) = name {
            if n == '+' || n == '*' {
                self.write_clipboard(&reg);
            } else if let Some(s) = slot(n) {
                self.store(s, reg.clone(), n.is_ascii_uppercase(), false);
            } else {
                self.store(0, reg.clone(), false, false);
            }
        }
        if multiline || reg_one || named {
            for n in (2..=9).rev() {
                self.slots[n] = self.slots[n - 1].take();
            }
            self.store(1, reg.clone(), false, true);
        }
        if (name.is_none() || matches!(name, Some('+' | '*'))) && !multiline {
            self.store(36, reg, false, true);
        }
    }

    /// The register for a put or `Ctrl-R`: `None` / `"` is the unnamed one (the clipboard).
    pub fn get(&mut self, name: Option<char>) -> Option<Register> {
        match name {
            None | Some('"') | Some('+') | Some('*') => {
                if let Some(reg) = self.read_clipboard() {
                    return Some(reg);
                }
                self.previous.and_then(|s| self.slots[s].clone())
            }
            Some('/') => self.search.clone().map(|t| Register::new(t, RegKind::Char)),
            Some('.') => self.inserted.clone().map(|t| Register::new(t, RegKind::Char)),
            Some(':') => self.command.clone().map(|t| Register::new(t, RegKind::Char)),
            Some('_') => None,
            Some(n) => slot(n).and_then(|s| self.slots[s].clone()),
        }
    }

    /// What vim's `getreg()` would show for `name` (the golden reads these). The unnamed one is
    /// the register written last, regardless of the clipboard.
    pub fn peek(&self, name: char) -> Option<Register> {
        match name {
            '"' => self.previous.and_then(|s| self.slots[s].clone()),
            '/' => self.search.clone().map(|t| Register::new(t, RegKind::Char)),
            n => slot(n).and_then(|s| self.slots[s].clone()),
        }
    }

    /// Sets a register as `:let @a = …` / `setreg()` would (macros recorded with `q`).
    pub fn set(&mut self, name: char, reg: Register) {
        if let Some(s) = slot(name) {
            let append = name.is_ascii_uppercase();
            let value = match (&self.slots[s], append) {
                (Some(old), true) => append_register(old, reg),
                _ => reg,
            };
            self.slots[s] = Some(value);
        }
    }

    /// `"1p` repeated with `.` uses `"2`, then `"3` … (vim's numbered-register redo).
    pub fn next_numbered(name: char) -> char {
        match name {
            '1'..='8' => char::from(name as u8 + 1),
            other => other,
        }
    }
}

fn append_register(old: &Register, new: Register) -> Register {
    match (old.kind, new.kind) {
        (RegKind::Line, _) => {
            let mut text = old.text.clone();
            text.push_str(&new.text);
            if !text.ends_with('\n') {
                text.push('\n');
            }
            Register::new(text, RegKind::Line)
        }
        (_, RegKind::Line) => {
            let mut text = old.text.clone();
            text.push('\n');
            text.push_str(&new.text);
            Register::new(text, RegKind::Line)
        }
        _ => Register::new(old.text.clone() + &new.text, old.kind),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn regs() -> Registers {
        Registers::new(Box::new(MemoryClipboard::default()))
    }

    #[test]
    fn yank_and_delete_registers_follow_vim() {
        let mut r = regs();
        r.yank(None, Register::new("abc", RegKind::Char));
        assert_eq!(r.peek('0').expect("0").text, "abc");
        r.delete(None, Register::new("x", RegKind::Char), false, false);
        assert_eq!(r.peek('-').expect("-").text, "x");
        assert_eq!(r.peek('"').expect("\"").text, "x");
        r.delete(None, Register::new("l1\n", RegKind::Line), true, false);
        r.delete(None, Register::new("l2\n", RegKind::Line), true, false);
        assert_eq!(r.peek('1').expect("1").text, "l2\n");
        assert_eq!(r.peek('2').expect("2").text, "l1\n");
        assert_eq!(r.peek('0').expect("0").text, "abc");
        r.yank(Some('a'), Register::new("A", RegKind::Char));
        r.yank(Some('A'), Register::new("B", RegKind::Char));
        assert_eq!(r.peek('a').expect("a").text, "AB");
        r.delete(Some('_'), Register::new("gone", RegKind::Char), false, false);
        assert_eq!(r.peek('"').expect("\"").text, "AB");
    }

    #[test]
    fn unnamed_register_is_the_clipboard() {
        let mut r = regs();
        r.yank(None, Register::new("line\n", RegKind::Line));
        assert_eq!(r.get(None).expect("clip").kind, RegKind::Line);
        r.clipboard_mut().set("from another app");
        let got = r.get(None).expect("clip");
        assert_eq!((got.text.as_str(), got.kind), ("from another app", RegKind::Char));
        r.clipboard_mut().set("two\nlines\n");
        assert_eq!(r.get(None).expect("clip").kind, RegKind::Line);
    }
}
