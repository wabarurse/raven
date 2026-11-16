//! Keys as the engine sees them, vim's `<>` notation for tests and the golden, and the form a
//! recorded macro is kept in (a register holds `ixx\x1b` after `qaixx<Esc>q`, as in vim).

use std::fmt;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Key {
    Char(char),
    /// Ctrl plus a letter or one of `[ \ ] ^ _` (`Ctrl('r')`, `Ctrl('^')`). Lower case.
    Ctrl(char),
    Esc,
    Enter,
    Backspace,
    Delete,
    Tab,
    ShiftTab,
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    PageUp,
    PageDown,
    /// A word to the left / right, as macOS text fields move on Option+← / Option+→ (vim's
    /// `<C-Left>` / `<C-Right>` in Insert mode and on the command line). The host sends them;
    /// Normal mode never sees them (it gets `b` / `w`).
    WordLeft,
    WordRight,
}

impl Key {
    /// Ctrl-[ is Esc, Ctrl-M Enter, Ctrl-I Tab, Ctrl-H Backspace, as a legacy terminal sends them.
    pub fn normalize(self) -> Key {
        match self {
            Key::Ctrl('[') => Key::Esc,
            Key::Ctrl('m') => Key::Enter,
            Key::Ctrl('i') => Key::Tab,
            Key::Ctrl('h') => Key::Backspace,
            Key::Ctrl(c) if c.is_ascii_uppercase() => Key::Ctrl(c.to_ascii_lowercase()),
            other => other,
        }
    }

    /// The character a register keeps for this key when a macro is recorded. Vim keeps the
    /// special keys (arrows, Backspace) as a three-byte code; raven keeps a private-use char.
    pub fn to_register_char(self) -> char {
        match self {
            Key::Char(c) => c,
            Key::Ctrl(c) => char::from((c as u8) & 0x1f),
            Key::Esc => '\x1b',
            Key::Enter => '\r',
            Key::Backspace => '\u{e000}',
            Key::Delete => '\u{e001}',
            Key::Tab => '\t',
            Key::ShiftTab => '\u{e002}',
            Key::Up => '\u{e003}',
            Key::Down => '\u{e004}',
            Key::Left => '\u{e005}',
            Key::Right => '\u{e006}',
            Key::Home => '\u{e007}',
            Key::End => '\u{e008}',
            Key::PageUp => '\u{e009}',
            Key::PageDown => '\u{e00a}',
            Key::WordLeft => '\u{e00b}',
            Key::WordRight => '\u{e00c}',
        }
    }

    pub fn from_register_char(c: char) -> Key {
        match c {
            '\x1b' => Key::Esc,
            '\r' | '\n' => Key::Enter,
            '\t' => Key::Tab,
            '\x08' | '\u{e000}' => Key::Backspace,
            '\u{e001}' => Key::Delete,
            '\u{e002}' => Key::ShiftTab,
            '\u{e003}' => Key::Up,
            '\u{e004}' => Key::Down,
            '\u{e005}' => Key::Left,
            '\u{e006}' => Key::Right,
            '\u{e007}' => Key::Home,
            '\u{e008}' => Key::End,
            '\u{e009}' => Key::PageUp,
            '\u{e00a}' => Key::PageDown,
            '\u{e00b}' => Key::WordLeft,
            '\u{e00c}' => Key::WordRight,
            c if (c as u32) < 0x20 => Key::Ctrl(char::from(c as u8 | 0x60)),
            c => Key::Char(c),
        }
    }
}

/// Keys from vim's notation: `ifoo<Esc>`, `<C-r>a`, `<lt>`, `<CR>`, `<BS>`.
pub fn parse_keys(notation: &str) -> Vec<Key> {
    let chars: Vec<char> = notation.chars().collect();
    let mut keys = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '<'
            && let Some(len) = chars[i + 1..].iter().position(|c| *c == '>')
            && let Some(key) = named(&chars[i + 1..i + 1 + len].iter().collect::<String>())
        {
            keys.push(key);
            i += len + 2;
            continue;
        }
        keys.push(Key::Char(chars[i]));
        i += 1;
    }
    keys
}

fn named(name: &str) -> Option<Key> {
    let lower = name.to_ascii_lowercase();
    Some(match lower.as_str() {
        "esc" => Key::Esc,
        "cr" | "enter" | "return" => Key::Enter,
        "bs" => Key::Backspace,
        "del" => Key::Delete,
        "tab" => Key::Tab,
        "s-tab" => Key::ShiftTab,
        "up" => Key::Up,
        "down" => Key::Down,
        "left" => Key::Left,
        "right" => Key::Right,
        "home" => Key::Home,
        "end" => Key::End,
        "pageup" => Key::PageUp,
        "pagedown" => Key::PageDown,
        "c-left" | "s-left" => Key::WordLeft,
        "c-right" | "s-right" => Key::WordRight,
        "lt" => Key::Char('<'),
        "bar" => Key::Char('|'),
        "bslash" => Key::Char('\\'),
        "space" => Key::Char(' '),
        _ => {
            let rest = lower.strip_prefix("c-")?;
            let mut it = rest.chars();
            let c = it.next()?;
            if it.next().is_some() {
                return None;
            }
            return Some(Key::Ctrl(c).normalize());
        }
    })
}

impl fmt::Display for Key {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Key::Char('<') => write!(f, "<lt>"),
            Key::Char(c) => write!(f, "{c}"),
            Key::Ctrl(c) => write!(f, "<C-{c}>"),
            Key::Esc => write!(f, "<Esc>"),
            Key::Enter => write!(f, "<CR>"),
            Key::Backspace => write!(f, "<BS>"),
            Key::Delete => write!(f, "<Del>"),
            Key::Tab => write!(f, "<Tab>"),
            Key::ShiftTab => write!(f, "<S-Tab>"),
            Key::Up => write!(f, "<Up>"),
            Key::Down => write!(f, "<Down>"),
            Key::Left => write!(f, "<Left>"),
            Key::Right => write!(f, "<Right>"),
            Key::Home => write!(f, "<Home>"),
            Key::End => write!(f, "<End>"),
            Key::PageUp => write!(f, "<PageUp>"),
            Key::PageDown => write!(f, "<PageDown>"),
            Key::WordLeft => write!(f, "<C-Left>"),
            Key::WordRight => write!(f, "<C-Right>"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notation_round_trips() {
        let keys = parse_keys("ifoo<Esc><C-r>a<lt>x<CR><C-[>");
        assert_eq!(
            keys,
            vec![
                Key::Char('i'),
                Key::Char('f'),
                Key::Char('o'),
                Key::Char('o'),
                Key::Esc,
                Key::Ctrl('r'),
                Key::Char('a'),
                Key::Char('<'),
                Key::Char('x'),
                Key::Enter,
                Key::Esc,
            ]
        );
        let text: String = keys.iter().map(|k| k.to_string()).collect();
        assert_eq!(text, "ifoo<Esc><C-r>a<lt>x<CR><Esc>");
        assert_eq!(parse_keys("<nope>").len(), 6);
    }

    #[test]
    fn register_form_is_vims_bytes() {
        for key in parse_keys("ix<Esc><CR><Tab><C-r><C-a><BS><Up>") {
            assert_eq!(Key::from_register_char(key.to_register_char()), key);
        }
        assert_eq!(Key::Esc.to_register_char(), '\x1b');
        assert_eq!(Key::Ctrl('r').to_register_char(), '\x12');
    }
}
