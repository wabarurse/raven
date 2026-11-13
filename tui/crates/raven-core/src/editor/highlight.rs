//! Code-block highlighting through syntect (E10), one line at a time.
//!
//! syntect parses a line given the state the line before left, so the editor keeps that state
//! per line of a code block and only re-highlights from an edited line on (`Editor::code_tokens`).
//! The grammars and the theme are loaded the first time a code block with a language is shown,
//! never at launch.

use std::sync::OnceLock;

use syntect::highlighting::{HighlightState, Highlighter, RangedHighlightIterator, Theme};
use syntect::parsing::{ParseState, ScopeStack, SyntaxSet};

fn syntaxes() -> &'static SyntaxSet {
    static SET: OnceLock<SyntaxSet> = OnceLock::new();
    SET.get_or_init(two_face::syntax::extra_newlines)
}

fn highlighter() -> &'static Highlighter<'static> {
    static THEME: OnceLock<Theme> = OnceLock::new();
    static HIGHLIGHTER: OnceLock<Highlighter<'static>> = OnceLock::new();
    HIGHLIGHTER.get_or_init(|| {
        let theme = THEME.get_or_init(|| {
            two_face::theme::extra().get(two_face::theme::EmbeddedThemeName::OneHalfDark).clone()
        });
        Highlighter::new(theme)
    })
}

/// Loads the grammars and the theme now (from a background thread at launch), so the first
/// code block shown does not wait for them.
pub fn warm() {
    syntaxes();
    highlighter();
}

/// Where the highlighter is after a line.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CodeState {
    parse: ParseState,
    highlight: HighlightState,
}

/// Names people write after ``` that the grammars know under another one.
fn alias(lang: &str) -> &str {
    match lang {
        "shell" | "zsh" | "console" => "sh",
        "golang" => "go",
        "c++" => "cpp",
        "node" => "js",
        "rustlang" => "rs",
        other => other,
    }
}

/// The language named by a code block's info string (its first word, as written).
pub fn language(info: &str) -> Option<&str> {
    info.trim_start_matches(['`', '~']).split_whitespace().next()
}

/// The state at the top of a code block in `lang`, or `None` when no grammar knows the name.
pub fn start(lang: &str) -> Option<CodeState> {
    let lang = lang.to_ascii_lowercase();
    let set = syntaxes();
    let syntax = set.find_syntax_by_token(alias(&lang))?;
    if syntax.name == set.find_syntax_plain_text().name {
        return None;
    }
    Some(CodeState {
        parse: ParseState::new(syntax),
        highlight: HighlightState::new(highlighter(), ScopeStack::new()),
    })
}

/// A line's tokens: `(chars, colour)` runs.
pub type Tokens = Vec<(u32, (u8, u8, u8))>;

/// Highlights one line, advancing `state` past it.
pub fn line(state: &mut CodeState, text: &str) -> Tokens {
    let mut with_break = String::with_capacity(text.len() + 1);
    with_break.push_str(text);
    with_break.push('\n');
    let Ok(ops) = state.parse.parse_line(&with_break, syntaxes()) else {
        return Vec::new();
    };
    let mut tokens = Tokens::new();
    for (style, piece, _) in
        RangedHighlightIterator::new(&mut state.highlight, &ops, &with_break, highlighter())
    {
        let chars = piece.trim_end_matches('\n').chars().count() as u32;
        if chars == 0 {
            continue;
        }
        let color = (style.foreground.r, style.foreground.g, style.foreground.b);
        match tokens.last_mut() {
            Some((count, last)) if *last == color => *count += chars,
            _ => tokens.push((chars, color)),
        }
    }
    tokens
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_known_language_gets_more_than_one_colour_and_covers_the_line() {
        let mut state = start("rust").expect("rust has a grammar");
        let text = "let x = \"str\"; // note";
        let tokens = line(&mut state, text);
        assert!(tokens.len() >= 3, "{tokens:?}");
        assert_eq!(tokens.iter().map(|(chars, _)| *chars as usize).sum::<usize>(), text.chars().count());
    }

    #[test]
    fn the_state_carries_a_block_comment_across_lines() {
        let mut state = start("rs").expect("rs is rust");
        let code = "let still = \"comment\";";
        assert!(line(&mut state.clone(), code).len() > 1);
        let before = state.clone();
        line(&mut state, "/* open");
        assert_ne!(state, before);
        let inside = line(&mut state, code);
        assert_eq!(inside.len(), 1, "one comment colour: {inside:?}");
        line(&mut state, "*/");
        assert!(line(&mut state, code).len() > 1);
        // A line that leaves the highlighter where it was compares equal: the editor relies on
        // this to keep the lines below an edit.
        let settled = state.clone();
        line(&mut state, code);
        assert_eq!(state, settled);
    }

    #[test]
    fn names_written_after_the_fence_resolve() {
        for lang in [
            "ts",
            "typescript",
            "js",
            "py",
            "python",
            "go",
            "sh",
            "bash",
            "shell",
            "json",
            "toml",
            "sql",
            "Rust",
            "swift",
            "svelte",
            "yaml",
            "html",
            "css",
        ] {
            assert!(start(lang).is_some(), "{lang}");
        }
        for lang in ["", "nonsense-lang", "text", "txt"] {
            assert!(start(lang).is_none(), "{lang:?}");
        }
        assert_eq!(language("```rust ignore"), Some("rust"));
        assert_eq!(language("~~~"), None);
    }
}
