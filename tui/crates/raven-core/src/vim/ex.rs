//! The `:` command line: ranges (`%`, `.`, `$`, `12`, `'a`, `'<,'>`, `/pat/`, `?pat?`, `+n`,
//! `-n`, `,` and `;`), a command name (abbreviations as vim allows them), `!`, and the argument.
//! The engine runs the editing commands itself (`:s`, `:d`, `:y`, `:j`, `:>`, `:<`, `:m`, `:t`,
//! `:noh`, `:u`, `:red`, `:{n}`); every other command goes to the host as [`ExCommand`] (V5
//! dispatches `:w :q :e :set :rename :attach …`).

/// One line address.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Base {
    /// `12`: a line number, 1-based as typed.
    Number(usize),
    /// `.`
    Current,
    /// `$`
    Last,
    /// `'a`, `'<`, `'>`
    Mark(char),
    /// `/pat/` (forward) or `?pat?`; an empty pattern is the last search.
    Search { pattern: String, forward: bool },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Address {
    /// `None` with an offset means relative to the current line (`+2`).
    pub base: Option<Base>,
    pub offset: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub enum Range {
    /// No range: the command's default (usually the current line).
    #[default]
    None,
    /// `%`
    Whole,
    One(Address),
    /// `a,b`; `;` makes the second address relative to the first.
    Two(Address, Address, bool),
}

#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct ExCommand {
    pub range: Range,
    /// As typed (`s`, `substitute`, `w`); empty for a bare range (`:12`).
    pub name: String,
    pub bang: bool,
    /// Everything after the name and `!`, leading blanks removed (`:s` keeps its delimiter).
    pub args: String,
}

impl ExCommand {
    /// Whether the name is `full` or an abbreviation of it at least `min` chars long, the way
    /// vim's command table reads `s[ubstitute]` (`is("substitute", 1)`).
    pub fn is(&self, full: &str, min: usize) -> bool {
        let n = self.name.len();
        n >= min && n <= full.len() && full.starts_with(self.name.as_str())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ParseError {
    BadRange(String),
    Trailing(String),
}

pub fn parse(line: &str) -> Result<ExCommand, ParseError> {
    let chars: Vec<char> = line.chars().collect();
    let mut i = 0;
    skip_blanks(&chars, &mut i);
    while chars.get(i) == Some(&':') {
        i += 1;
        skip_blanks(&chars, &mut i);
    }
    let range = parse_range(&chars, &mut i)?;
    skip_blanks(&chars, &mut i);
    let start = i;
    match chars.get(i) {
        Some(c) if c.is_ascii_alphabetic() => {
            while chars.get(i).is_some_and(|c| c.is_ascii_alphabetic()) {
                i += 1;
            }
            // `:s` and friends take a delimiter right after the name (`:s/a/b/`, `:s#a#b#`);
            // `:substitute` spelt out reads letters up to the delimiter.
            let word: String = chars[start..i].iter().collect();
            if word.starts_with('s') && !is_s_word(&word) {
                i = start + 1;
            }
        }
        Some('&' | '<' | '>' | '!' | '=' | '~' | '#' | '@' | '*') => {
            let c = chars[i];
            i += 1;
            // `:<<<` / `:>>>` shift by more levels.
            if c == '<' || c == '>' {
                while chars.get(i) == Some(&c) {
                    i += 1;
                }
            }
            if c == '&' && chars.get(i) == Some(&'&') {
                i += 1;
            }
        }
        _ => {}
    }
    let name: String = chars[start..i].iter().collect();
    let mut bang = false;
    if chars.get(i) == Some(&'!') && !name.is_empty() && name != "!" {
        bang = true;
        i += 1;
    }
    let rest: String = chars[i..].iter().collect();
    Ok(ExCommand { range, name, bang, args: rest.trim_start().to_string() })
}

/// Words starting with `s` that are commands of their own rather than `:s` plus flags.
fn is_s_word(word: &str) -> bool {
    const WORDS: &[&str] = &[
        "set",
        "setlocal",
        "setglobal",
        "se",
        "share",
        "settings",
        "sync",
        "suspend",
        "sus",
        "substitute",
        "su",
        "sub",
        "subs",
        "subst",
        "substi",
        "substit",
        "substitu",
        "substitut",
        "sort",
        "sor",
        "split",
        "sp",
        "source",
        "so",
        "silent",
        "sil",
        "stop",
        "st",
        "sleep",
        "sl",
        "startinsert",
        "star",
        "smagic",
        "snomagic",
        "sm",
        "sno",
    ];
    WORDS.contains(&word) || (word.len() > 1 && !word.chars().skip(1).all(|c| "cegiInp#lr&".contains(c)))
}

fn skip_blanks(chars: &[char], i: &mut usize) {
    while chars.get(*i).is_some_and(|c| *c == ' ' || *c == '\t') {
        *i += 1;
    }
}

fn parse_range(chars: &[char], i: &mut usize) -> Result<Range, ParseError> {
    if chars.get(*i) == Some(&'%') {
        *i += 1;
        return Ok(Range::Whole);
    }
    let Some(first) = parse_address(chars, i)? else {
        // `,5` means `.,5`.
        if chars.get(*i) == Some(&',') || chars.get(*i) == Some(&';') {
            let semi = chars[*i] == ';';
            *i += 1;
            let second = parse_address(chars, i)?.unwrap_or(Address { base: Some(Base::Current), offset: 0 });
            return Ok(Range::Two(Address { base: Some(Base::Current), offset: 0 }, second, semi));
        }
        return Ok(Range::None);
    };
    skip_blanks(chars, i);
    if let Some(&sep) = chars.get(*i)
        && (sep == ',' || sep == ';')
    {
        *i += 1;
        skip_blanks(chars, i);
        let second = parse_address(chars, i)?.unwrap_or(Address { base: Some(Base::Current), offset: 0 });
        return Ok(Range::Two(first, second, sep == ';'));
    }
    Ok(Range::One(first))
}

fn parse_address(chars: &[char], i: &mut usize) -> Result<Option<Address>, ParseError> {
    skip_blanks(chars, i);
    let base = match chars.get(*i) {
        Some('.') => {
            *i += 1;
            Some(Base::Current)
        }
        Some('$') => {
            *i += 1;
            Some(Base::Last)
        }
        Some('\'') => {
            let m = *chars.get(*i + 1).ok_or_else(|| ParseError::BadRange("'".into()))?;
            *i += 2;
            Some(Base::Mark(m))
        }
        Some(&d) if d == '/' || d == '?' => {
            *i += 1;
            let mut pattern = String::new();
            while let Some(&c) = chars.get(*i) {
                if c == d {
                    *i += 1;
                    break;
                }
                if c == '\\' && chars.get(*i + 1) == Some(&d) {
                    pattern.push(d);
                    *i += 2;
                    continue;
                }
                pattern.push(c);
                *i += 1;
            }
            Some(Base::Search { pattern, forward: d == '/' })
        }
        Some(c) if c.is_ascii_digit() => {
            let mut n = 0usize;
            while let Some(d) = chars.get(*i).and_then(|c| c.to_digit(10)) {
                n = n.saturating_mul(10).saturating_add(d as usize);
                *i += 1;
            }
            Some(Base::Number(n))
        }
        _ => None,
    };
    let mut offset = 0i64;
    let mut any_offset = false;
    while let Some(&c) = chars.get(*i) {
        if c != '+' && c != '-' {
            break;
        }
        *i += 1;
        let mut n = 0i64;
        let mut digits = false;
        while let Some(d) = chars.get(*i).and_then(|c| c.to_digit(10)) {
            n = n * 10 + d as i64;
            digits = true;
            *i += 1;
        }
        if !digits {
            n = 1;
        }
        offset += if c == '+' { n } else { -n };
        any_offset = true;
    }
    if base.is_none() && !any_offset {
        return Ok(None);
    }
    Ok(Some(Address { base, offset }))
}

/// `:s/pat/rep/flags count`. `None` pattern / replacement: `:s` alone or `:&` (repeat the last).
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct Substitute {
    pub pattern: Option<String>,
    pub replacement: Option<String>,
    pub global: bool,
    pub ignore_case: Option<bool>,
    pub count_only: bool,
    pub no_error: bool,
    /// `&` as the first flag: keep the flags of the last substitute.
    pub keep_flags: bool,
    pub count: Option<usize>,
}

pub fn parse_substitute(args: &str) -> Substitute {
    let chars: Vec<char> = args.chars().collect();
    let mut sub = Substitute::default();
    let mut i = 0;
    if let Some(&d) = chars.first()
        && !d.is_alphanumeric()
        && d != ' '
        && d != '"'
        && d != '|'
        && d != '&'
    {
        i = 1;
        let part = |i: &mut usize| -> (String, bool) {
            let mut s = String::new();
            while let Some(&c) = chars.get(*i) {
                if c == d {
                    *i += 1;
                    return (s, true);
                }
                if c == '\\' && chars.get(*i + 1) == Some(&d) {
                    s.push(d);
                    *i += 2;
                    continue;
                }
                if c == '\\' && *i + 1 < chars.len() {
                    s.push(c);
                    s.push(chars[*i + 1]);
                    *i += 2;
                    continue;
                }
                s.push(c);
                *i += 1;
            }
            (s, false)
        };
        let (pattern, closed) = part(&mut i);
        sub.pattern = Some(pattern);
        sub.replacement = Some(if closed { part(&mut i).0 } else { String::new() });
    }
    while let Some(&c) = chars.get(i) {
        match c {
            '&' if i == 0 || chars[i - 1] == chars[0] => sub.keep_flags = true,
            'g' => sub.global = !sub.global,
            'i' => sub.ignore_case = Some(true),
            'I' => sub.ignore_case = Some(false),
            'n' => sub.count_only = true,
            'e' => sub.no_error = true,
            'c' | 'r' | 'p' | '#' | 'l' => {}
            _ => break,
        }
        i += 1;
    }
    while chars.get(i) == Some(&' ') {
        i += 1;
    }
    let digits: String = chars[i..].iter().take_while(|c| c.is_ascii_digit()).collect();
    if !digits.is_empty() {
        sub.count = digits.parse().ok();
    }
    sub
}

#[cfg(test)]
mod tests {
    use super::*;

    fn addr(base: Base, offset: i64) -> Address {
        Address { base: Some(base), offset }
    }

    #[test]
    fn ranges_and_names() {
        let c = parse("%s/a/b/g").expect("parses");
        assert_eq!((c.range.clone(), c.name.as_str(), c.args.as_str()), (Range::Whole, "s", "/a/b/g"));
        assert!(c.is("substitute", 1));
        let c = parse("'<,'>s/x/y/").expect("parses");
        assert_eq!(c.range, Range::Two(addr(Base::Mark('<'), 0), addr(Base::Mark('>'), 0), false));
        let c = parse("12").expect("parses");
        assert_eq!((c.range, c.name.as_str()), (Range::One(addr(Base::Number(12), 0)), ""));
        let c = parse(".,+2d").expect("parses");
        assert_eq!(c.range, Range::Two(addr(Base::Current, 0), Address { base: None, offset: 2 }, false));
        let c = parse("q!").expect("parses");
        assert_eq!((c.name.as_str(), c.bang), ("q", true));
        let c = parse("e Some title").expect("parses");
        assert_eq!((c.name.as_str(), c.args.as_str()), ("e", "Some title"));
        let c = parse("/foo/,$-1y").expect("parses");
        assert_eq!(
            c.range,
            Range::Two(
                addr(Base::Search { pattern: "foo".into(), forward: true }, 0),
                addr(Base::Last, -1),
                false
            )
        );
        let c = parse("set nu").expect("parses");
        assert_eq!((c.name.as_str(), c.args.as_str()), ("set", "nu"));
        let c = parse("sg").expect("parses");
        assert_eq!((c.name.as_str(), c.args.as_str()), ("s", "g"));
        let c = parse("noh").expect("parses");
        assert!(c.is("nohlsearch", 3));
        let c = parse(">>").expect("parses");
        assert_eq!(c.name, ">>");
    }

    #[test]
    fn substitute_args() {
        let s = parse_substitute("/a\\/b/c&/gi 3");
        assert_eq!(s.pattern.as_deref(), Some("a/b"));
        assert_eq!(s.replacement.as_deref(), Some("c&"));
        assert!(s.global);
        assert_eq!(s.ignore_case, Some(true));
        assert_eq!(s.count, Some(3));
        let s = parse_substitute("#x#y");
        assert_eq!((s.pattern.as_deref(), s.replacement.as_deref()), (Some("x"), Some("y")));
        let s = parse_substitute("");
        assert_eq!(s.pattern, None);
    }
}
