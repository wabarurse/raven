//! A key with its modifiers, in one normal form, and what a legacy terminal makes of it.

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Chord {
    pub code: KeyCode,
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
}

impl Chord {
    pub const fn key(code: KeyCode) -> Self {
        Self { code, ctrl: false, alt: false, shift: false }
    }
    /// A printable key on its own, e.g. `+`. Shift is part of the character.
    pub const fn char(c: char) -> Self {
        Self::key(KeyCode::Char(c))
    }
    /// Ctrl with a letter or sign — the desktop's ⌘ chords.
    pub const fn ctrl(c: char) -> Self {
        Self::key(KeyCode::Char(c)).with_ctrl()
    }
    pub const fn with_ctrl(mut self) -> Self {
        self.ctrl = true;
        self
    }
    pub const fn alt(mut self) -> Self {
        self.alt = true;
        self
    }
    pub const fn shift(mut self) -> Self {
        self.shift = true;
        self
    }

    /// The normal form of a key press. Letters are lower-case with shift as a flag when Ctrl or
    /// Alt is held; without them a character is just that character (`+`, `Q`), and Shift-Tab
    /// is `BackTab`.
    ///
    /// ⌘ is Ctrl: a terminal speaking the kitty keyboard protocol reports a ⌘ chord it does
    /// not keep for itself (⌘Z, ⌘⇧Z in kitty, Ghostty, WezTerm) as Super, and it does what
    /// the desktop's ⌘ chord does instead of typing the letter.
    pub fn from_event(key: KeyEvent) -> Self {
        let ctrl = key.modifiers.intersects(KeyModifiers::CONTROL | KeyModifiers::SUPER);
        let alt = key.modifiers.contains(KeyModifiers::ALT);
        let shift = key.modifiers.contains(KeyModifiers::SHIFT);
        match key.code {
            KeyCode::Char(c) if ctrl || alt => {
                let lower = c.to_lowercase().next().unwrap_or(c);
                Self { code: KeyCode::Char(lower), ctrl, alt, shift: shift || c.is_uppercase() }
            }
            KeyCode::Char(c) => Self::char(c),
            KeyCode::BackTab => Self { code: KeyCode::BackTab, ctrl, alt, shift: false },
            KeyCode::Tab if shift => Self { code: KeyCode::BackTab, ctrl, alt, shift: false },
            code => Self { code, ctrl, alt, shift },
        }
    }

    /// The key press a terminal reports for this chord (tests, scripted runs).
    pub fn to_event(self) -> KeyEvent {
        let mut modifiers = KeyModifiers::NONE;
        modifiers.set(KeyModifiers::CONTROL, self.ctrl);
        modifiers.set(KeyModifiers::ALT, self.alt);
        modifiers.set(KeyModifiers::SHIFT, self.shift || self.code == KeyCode::BackTab);
        KeyEvent::new(self.code, modifiers)
    }
}

/// What a terminal without the kitty keyboard protocol delivers for `chord`, as crossterm
/// decodes it. Such a terminal sends one byte for a Ctrl chord, so shift is lost, several
/// chords share a byte with a named key, and the bytes 0x1C–0x1F come out as Ctrl-4 … Ctrl-7.
pub fn legacy_form(chord: Chord) -> Chord {
    let Chord { code, ctrl, alt, .. } = chord;
    match code {
        KeyCode::Char(c) if ctrl => {
            let folded = match c {
                'i' => KeyCode::Tab,
                'm' | 'j' => KeyCode::Enter,
                '[' => KeyCode::Esc,
                '\\' => KeyCode::Char('4'),
                ']' => KeyCode::Char('5'),
                '^' => KeyCode::Char('6'),
                '/' | '_' => KeyCode::Char('7'),
                _ => KeyCode::Char(c),
            };
            match folded {
                KeyCode::Char(c) => Chord { code: KeyCode::Char(c), ctrl: true, alt, shift: false },
                named => Chord { code: named, ctrl: false, alt, shift: false },
            }
        }
        // Enter, Tab and Esc are single bytes: no modifier but Alt (an ESC prefix) survives.
        KeyCode::Enter | KeyCode::Tab | KeyCode::Esc => Chord { code, ctrl: false, alt, shift: false },
        // Ctrl-Backspace is 0x08, which reads as Ctrl-H.
        KeyCode::Backspace if ctrl => Chord { code: KeyCode::Char('h'), ctrl: true, alt, shift: false },
        KeyCode::Backspace => Chord { code, ctrl: false, alt, shift: false },
        // Arrows, Home / End, paging, Delete and the function keys carry modifiers as CSI parameters.
        _ => chord,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folds_the_way_a_legacy_terminal_does() {
        assert_eq!(legacy_form(Chord::ctrl('i')), Chord::key(KeyCode::Tab));
        assert_eq!(legacy_form(Chord::ctrl('z').shift()), Chord::ctrl('z'));
        assert_eq!(legacy_form(Chord::ctrl('\\')), Chord::ctrl('4'));
        assert_eq!(legacy_form(Chord::ctrl('/')), Chord::ctrl('7'));
        assert_eq!(legacy_form(Chord::key(KeyCode::Enter).with_ctrl()), Chord::key(KeyCode::Enter));
        assert_eq!(legacy_form(Chord::key(KeyCode::Backspace).with_ctrl()), Chord::ctrl('h'));
        assert_eq!(legacy_form(Chord::key(KeyCode::Backspace).alt()), Chord::key(KeyCode::Backspace).alt());
        let shift_left = Chord::key(KeyCode::Left).shift();
        assert_eq!(legacy_form(shift_left), shift_left);
    }

    #[test]
    fn command_is_ctrl_where_the_terminal_reports_it() {
        let cmd_z = KeyEvent::new(KeyCode::Char('z'), KeyModifiers::SUPER);
        assert_eq!(Chord::from_event(cmd_z), Chord::ctrl('z'));
        let cmd_shift_z = KeyEvent::new(KeyCode::Char('Z'), KeyModifiers::SUPER | KeyModifiers::SHIFT);
        assert_eq!(Chord::from_event(cmd_shift_z), Chord::ctrl('z').shift());
    }

    #[test]
    fn a_key_press_and_its_chord_round_trip() {
        for chord in [
            Chord::ctrl('n'),
            Chord::ctrl('z').shift(),
            Chord::char('+'),
            Chord::key(KeyCode::BackTab),
            Chord::key(KeyCode::Left).alt().shift(),
        ] {
            assert_eq!(Chord::from_event(chord.to_event()), chord);
        }
    }
}
