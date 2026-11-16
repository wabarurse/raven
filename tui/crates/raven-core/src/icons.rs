//! Every icon the terminal app draws, in one place (owner 2026-11-16: "dont use emojis, use a
//! proper component lib").
//!
//! Two sets, chosen by `[display] icons` in settings.toml (`raven-tui settings set icons
//! nerd|ascii`):
//!
//! - **`nerd`** (the default): [Nerd Fonts](https://www.nerdfonts.com) symbols. Each codepoint below
//!   is copied from the upstream `glyphnames.json` (Nerd Fonts 3.5.1,
//!   <https://github.com/ryanoasis/nerd-fonts/blob/master/glyphnames.json>) and named after its
//!   entry there (`nf-fa-lock` is `"fa-lock"`). Only the Font Awesome (`nf-fa-*`) and Codicons
//!   (`nf-cod-*`) ranges are used: they sit in the Basic Multilingual Plane's Private Use Area
//!   and kept their codepoints from Nerd Fonts 2 to 3 (the Material Design ones moved).
//!   Ghostty, kitty and WezTerm ship these symbols built in, so they render without a patched
//!   font; anywhere else a Nerd Font (or "Symbols Nerd Font Mono" as a fallback font) has to be
//!   installed.
//! - **`ascii`**: one printable ASCII character each, for a terminal without the symbols.
//!
//! Every icon of both sets is one character, one terminal cell wide (`unicode-width`: the
//! Private Use Area is narrow), and monochrome, and is always drawn followed by a space. That
//! space is the room Ghostty and kitty give a Nerd Font symbol that is wider than its cell, so
//! a column of rows stays aligned whichever set is in use. `tests::every_icon_is_one_cell`
//! holds both sets to it.
//!
//! The set in use belongs to the thread that draws (the UI thread): the runtime picks it at
//! launch and on a settings reload ([`set`]); each test thread starts at the default.
//! Bullets, task boxes, the quote bar, arrows and box drawing are typography, not icons: they
//! stay the plain Unicode characters every font has.

use std::cell::Cell;

/// Which glyphs the icons are drawn with.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Set {
    #[default]
    Nerd,
    Ascii,
}

impl Set {
    /// The names `[display] icons` takes.
    pub const NAMES: &'static [&'static str] = &["nerd", "ascii"];

    pub fn named(name: &str) -> Option<Self> {
        match name {
            "nerd" => Some(Self::Nerd),
            "ascii" => Some(Self::Ascii),
            _ => None,
        }
    }

    pub const fn name(self) -> &'static str {
        match self {
            Self::Nerd => "nerd",
            Self::Ascii => "ascii",
        }
    }
}

/// What an icon stands for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Icon {
    /// A note nobody else can open (the list rows, the editor's header, the share popup).
    Private,
    /// A public note: its `/share/note/{id}` page answers.
    Public,
    /// A handwritten note's row.
    Handwritten,
    /// The card of an embedded picture.
    Picture,
    /// The card of an embedded PDF.
    Pdf,
    /// The card of an embedded video.
    Video,
    /// Refine (the refine bar).
    Refine,
    /// A folded date group of the notes list, and an open one.
    Folded,
    Unfolded,
    // Callout headers (`> [!note]` …), by the desktop's style types.
    Note,
    Info,
    Tip,
    Warning,
    Danger,
    Success,
    Question,
    Quote,
    Example,
    Bug,
}

impl Icon {
    pub const ALL: &'static [Icon] = &[
        Icon::Private,
        Icon::Public,
        Icon::Handwritten,
        Icon::Picture,
        Icon::Pdf,
        Icon::Video,
        Icon::Refine,
        Icon::Folded,
        Icon::Unfolded,
        Icon::Note,
        Icon::Info,
        Icon::Tip,
        Icon::Warning,
        Icon::Danger,
        Icon::Success,
        Icon::Question,
        Icon::Quote,
        Icon::Example,
        Icon::Bug,
    ];

    /// The Nerd Fonts symbol: `(glyphnames.json name, glyph)`.
    pub const fn nerd(self) -> (&'static str, &'static str) {
        match self {
            Icon::Private => ("fa-lock", "\u{f023}"),
            Icon::Public => ("fa-globe", "\u{f0ac}"),
            Icon::Handwritten => ("fa-pencil", "\u{f040}"),
            Icon::Picture => ("fa-file_image_o", "\u{f1c5}"),
            Icon::Pdf => ("fa-file_pdf_o", "\u{f1c1}"),
            Icon::Video => ("fa-file_video_o", "\u{f1c8}"),
            Icon::Refine => ("cod-sparkle", "\u{ec10}"),
            Icon::Folded => ("fa-caret_right", "\u{f0da}"),
            Icon::Unfolded => ("fa-caret_down", "\u{f0d7}"),
            Icon::Note => ("fa-pencil_square_o", "\u{f044}"),
            Icon::Info => ("fa-info_circle", "\u{f05a}"),
            Icon::Tip => ("fa-lightbulb_o", "\u{f0eb}"),
            Icon::Warning => ("fa-warning", "\u{f071}"),
            Icon::Danger => ("fa-ban", "\u{f05e}"),
            Icon::Success => ("fa-check", "\u{f00c}"),
            Icon::Question => ("fa-question_circle", "\u{f059}"),
            Icon::Quote => ("fa-quote_left", "\u{f10d}"),
            Icon::Example => ("fa-list_ul", "\u{f0ca}"),
            Icon::Bug => ("fa-bug", "\u{f188}"),
        }
    }

    /// The ASCII stand-in.
    pub const fn ascii(self) -> &'static str {
        match self {
            Icon::Private => "-",
            Icon::Public => "@",
            Icon::Handwritten => "~",
            Icon::Picture => "#",
            Icon::Pdf => "=",
            Icon::Video => ">",
            Icon::Refine => "*",
            Icon::Folded => ">",
            Icon::Unfolded => "v",
            Icon::Note => "~",
            Icon::Info => "i",
            Icon::Tip => "*",
            Icon::Warning => "!",
            Icon::Danger => "x",
            Icon::Success => "+",
            Icon::Question => "?",
            Icon::Quote => "\"",
            Icon::Example => "=",
            Icon::Bug => "#",
        }
    }

    pub const fn glyph_in(self, set: Set) -> &'static str {
        match set {
            Set::Nerd => self.nerd().1,
            Set::Ascii => self.ascii(),
        }
    }

    /// The glyph in the set this thread draws with.
    pub fn glyph(self) -> &'static str {
        self.glyph_in(current())
    }
}

thread_local! {
    static CURRENT: Cell<Set> = const { Cell::new(Set::Nerd) };
}

/// The set this thread draws with.
pub fn current() -> Set {
    CURRENT.with(Cell::get)
}

/// Draws with `set` on this thread from now on.
pub fn set(set: Set) {
    CURRENT.with(|current| current.set(set));
}

/// A note's share state: a lock when private, a globe when public.
pub fn share(public: bool) -> &'static str {
    if public { Icon::Public } else { Icon::Private }.glyph()
}

#[cfg(test)]
mod tests {
    use super::*;
    use unicode_width::UnicodeWidthStr;

    #[test]
    fn every_icon_is_one_cell() {
        for &icon in Icon::ALL {
            for set in [Set::Nerd, Set::Ascii] {
                let glyph = icon.glyph_in(set);
                assert_eq!(glyph.chars().count(), 1, "{icon:?} in {set:?}");
                assert_eq!(glyph.width(), 1, "{icon:?} in {set:?}");
            }
        }
    }

    #[test]
    fn nerd_glyphs_are_private_use_and_ascii_ones_printable() {
        for &icon in Icon::ALL {
            let c = icon.nerd().1.chars().next().unwrap_or_default();
            // The BMP's Private Use Area: no emoji presentation, no colour, no font fallback
            // to an emoji font.
            assert!(('\u{e000}'..='\u{f8ff}').contains(&c), "{icon:?}: {c:?}");
            let a = icon.ascii().chars().next().unwrap_or_default();
            assert!(a.is_ascii_graphic(), "{icon:?}: {a:?}");
        }
    }

    #[test]
    fn the_codepoints_are_the_upstream_ones() {
        // A spot check against glyphnames.json 3.5.1 (the full table is above).
        assert_eq!(Icon::Private.nerd(), ("fa-lock", "\u{f023}"));
        assert_eq!(Icon::Public.nerd(), ("fa-globe", "\u{f0ac}"));
        assert_eq!(Icon::Pdf.nerd(), ("fa-file_pdf_o", "\u{f1c1}"));
        assert_eq!(Icon::Refine.nerd(), ("cod-sparkle", "\u{ec10}"));
    }

    #[test]
    fn the_set_belongs_to_the_thread() {
        assert_eq!(current(), Set::Nerd);
        set(Set::Ascii);
        assert_eq!(share(false), "-");
        assert_eq!(share(true), "@");
        std::thread::spawn(|| assert_eq!(current(), Set::Nerd)).join().expect("joins");
        set(Set::Nerd);
        assert_eq!(share(false), "\u{f023}");
        assert_eq!(Set::named("ascii"), Some(Set::Ascii));
        assert_eq!(Set::named("emoji"), None);
    }
}
