//! Search. Patterns are typed in vim's syntax ('magic': `\(…\)`, `\|`, `\+`, `\=`, `\{n,m}`,
//! `\<…\>`, `\s` …, `\v` and `\V` switch modes, `\c` / `\C` force the case) and run on Rust's
//! `regex` after [`translate`]. Case follows 'ignorecase' + 'smartcase'.

use super::doc::{Doc, Pos};
use regex::{Regex, RegexBuilder};

/// A pattern ready to run.
#[derive(Clone, Debug)]
pub struct Pattern {
    pub regex: Regex,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Magic {
    Very,
    Normal,
    No,
}

/// Turns a vim pattern into Rust regex syntax. Returns the translated pattern and the case
/// forced by `\c` (`Some(true)`, ignore) or `\C` (`Some(false)`).
pub fn translate(pattern: &str) -> (String, Option<bool>) {
    let chars: Vec<char> = pattern.chars().collect();
    let mut out = String::new();
    let mut case = None;
    let mut magic = Magic::Normal;
    let mut i = 0;
    let n = chars.len();
    // Whether `c` (escaped or not, per the mode) is a special atom.
    let special = |c: char, escaped: bool, magic: Magic| -> bool {
        match magic {
            Magic::Very => !escaped && "()|+?={}@<>".contains(c) || (!escaped && ".*[~^$".contains(c)),
            Magic::Normal => {
                if ".*[~".contains(c) {
                    !escaped
                } else {
                    escaped && "()|+?={}<>".contains(c)
                }
            }
            Magic::No => escaped && "()|+?={}<>.*[~".contains(c),
        }
    };
    while i < n {
        let c = chars[i];
        let escaped = c == '\\' && i + 1 < n;
        let atom = if escaped { chars[i + 1] } else { c };
        let width = if escaped { 2 } else { 1 };
        if escaped {
            match atom {
                'c' => {
                    case = Some(true);
                    i += 2;
                    continue;
                }
                'C' => {
                    case = Some(false);
                    i += 2;
                    continue;
                }
                'v' => {
                    magic = Magic::Very;
                    i += 2;
                    continue;
                }
                'm' => {
                    magic = Magic::Normal;
                    i += 2;
                    continue;
                }
                'M' | 'V' => {
                    magic = Magic::No;
                    i += 2;
                    continue;
                }
                's' => out.push_str("[ \\t]"),
                'S' => out.push_str("[^ \\t\\n]"),
                'd' => out.push_str("[0-9]"),
                'D' => out.push_str("[^0-9\\n]"),
                'w' => out.push_str("[0-9A-Za-z_]"),
                'W' => out.push_str("[^0-9A-Za-z_\\n]"),
                'a' => out.push_str("[A-Za-z]"),
                'A' => out.push_str("[^A-Za-z\\n]"),
                'l' => out.push_str("[a-z]"),
                'L' => out.push_str("[^a-z\\n]"),
                'u' => out.push_str("[A-Z]"),
                'U' => out.push_str("[^A-Z\\n]"),
                'x' => out.push_str("[0-9A-Fa-f]"),
                'X' => out.push_str("[^0-9A-Fa-f\\n]"),
                'h' => out.push_str("[A-Za-z_]"),
                'H' => out.push_str("[^A-Za-z_\\n]"),
                'k' | 'i' | 'f' | 'p' => out.push_str("[^ \\t\\n]"),
                'n' => out.push_str("\\n"),
                't' => out.push_str("\\t"),
                'e' => out.push_str("\\x1b"),
                'r' => out.push_str("\\r"),
                '_' if chars.get(i + 2) == Some(&'s') => {
                    out.push_str("\\s");
                    i += 3;
                    continue;
                }
                '%' if chars.get(i + 2) == Some(&'(') => {
                    out.push_str("(?:");
                    i += 3;
                    continue;
                }
                'z' if matches!(chars.get(i + 2), Some('s') | Some('e')) => {
                    // \zs / \ze are not supported by `regex`; dropped (the match is wider).
                    i += 3;
                    continue;
                }
                _ => {}
            }
            if !matches!(
                atom,
                's' | 'S'
                    | 'd'
                    | 'D'
                    | 'w'
                    | 'W'
                    | 'a'
                    | 'A'
                    | 'l'
                    | 'L'
                    | 'u'
                    | 'U'
                    | 'x'
                    | 'X'
                    | 'h'
                    | 'H'
                    | 'k'
                    | 'i'
                    | 'f'
                    | 'p'
                    | 'n'
                    | 't'
                    | 'e'
                    | 'r'
            ) {
                // fall through to the generic handling below
            } else {
                i += 2;
                continue;
            }
        }
        if special(atom, escaped, magic) {
            match atom {
                '(' => out.push('('),
                ')' => out.push(')'),
                '|' => out.push('|'),
                '+' => out.push('+'),
                '?' | '=' => out.push('?'),
                '*' => out.push('*'),
                '.' => out.push('.'),
                '<' | '>' => out.push_str("\\b"),
                '~' => {}
                '{' => {
                    // \{n,m}, \{-n,m} (lazy), closed by `}` or `\}`.
                    let mut j = i + width;
                    let mut body = String::new();
                    while j < n && chars[j] != '}' {
                        if chars[j] != '\\' {
                            body.push(chars[j]);
                        }
                        j += 1;
                    }
                    let lazy = body.starts_with('-');
                    let body = body.trim_start_matches('-');
                    let quant = if body.is_empty() {
                        "*".to_string()
                    } else if body.starts_with(',') {
                        format!("{{0{body}}}")
                    } else {
                        format!("{{{body}}}")
                    };
                    out.push_str(&quant);
                    if lazy {
                        out.push('?');
                    }
                    i = j + 1;
                    continue;
                }
                '[' => {
                    // A collection: copied up to its `]`, with vim's escapes inside.
                    let mut j = i + width;
                    let mut body = String::from("[");
                    if chars.get(j) == Some(&'^') {
                        body.push('^');
                        j += 1;
                    }
                    if chars.get(j) == Some(&']') {
                        body.push_str("\\]");
                        j += 1;
                    }
                    let mut closed = false;
                    while j < n {
                        let d = chars[j];
                        if d == ']' {
                            closed = true;
                            break;
                        }
                        if d == '\\' && j + 1 < n {
                            let e = chars[j + 1];
                            match e {
                                'n' => body.push_str("\\n"),
                                't' => body.push_str("\\t"),
                                'e' => body.push_str("\\x1b"),
                                '\\' | ']' | '^' | '-' => {
                                    body.push('\\');
                                    body.push(e);
                                }
                                other => {
                                    body.push_str("\\\\");
                                    push_class_char(&mut body, other);
                                }
                            }
                            j += 2;
                            continue;
                        }
                        if d == '[' && chars.get(j + 1) == Some(&':') {
                            // [:alpha:] and friends pass through.
                            if let Some(end) =
                                (j + 2..n.saturating_sub(1)).find(|&k| chars[k] == ':' && chars[k + 1] == ']')
                            {
                                body.extend(&chars[j..end + 2]);
                                j = end + 2;
                                continue;
                            }
                        }
                        push_class_char(&mut body, d);
                        j += 1;
                    }
                    if closed {
                        body.push(']');
                        out.push_str(&body);
                        i = j + 1;
                    } else {
                        out.push_str("\\[");
                        i += width;
                    }
                    continue;
                }
                '^' => out.push('^'),
                '$' => out.push('$'),
                '@' => out.push('@'),
                _ => push_literal(&mut out, atom),
            }
            i += width;
            continue;
        }
        // Not special: anchors by position, everything else literal.
        if !escaped && atom == '^' && (out.is_empty() || out.ends_with('(') || out.ends_with('|')) {
            out.push('^');
        } else if !escaped
            && atom == '$'
            && (i + 1 == n || matches!(chars.get(i + 1..i + 3), Some(['\\', '|']) | Some(['\\', ')'])))
        {
            out.push('$');
        } else {
            push_literal(&mut out, atom);
        }
        i += width;
    }
    (out, case)
}

fn push_literal(out: &mut String, c: char) {
    if "\\.+*?()|[]{}^$#&-~".contains(c) {
        out.push('\\');
    }
    out.push(c);
}

fn push_class_char(out: &mut String, c: char) {
    if "[&~".contains(c) {
        out.push('\\');
    }
    out.push(c);
}

/// Whether a pattern has an upper-case letter that is not part of an escape (`smartcase`).
pub fn has_upper(pattern: &str) -> bool {
    let mut chars = pattern.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            chars.next();
            continue;
        }
        if c.is_uppercase() {
            return true;
        }
    }
    false
}

/// Compiles a vim pattern. `smart`: apply smartcase (searches typed with `/`; `*` and `#` don't).
pub fn compile(pattern: &str, ignorecase: bool, smartcase: bool, smart: bool) -> Option<Pattern> {
    let (rx, forced) = translate(pattern);
    let ignore = forced.unwrap_or(ignorecase && !(smartcase && smart && has_upper(pattern)));
    let regex = RegexBuilder::new(&rx).case_insensitive(ignore).multi_line(true).build().ok()?;
    Some(Pattern { regex })
}

/// Finds the next match from `from` (vim's `searchit`): forward, the first match starting after
/// `from`; backward, the last one starting before it; wrapping around when `wrap`. Returns the
/// match's start and end as char offsets. Patterns without a line break are run line by line from
/// the cursor outwards, so a search near the cursor in a long note costs a few lines.
pub fn find(
    doc: &Doc,
    pat: &Pattern,
    from: Pos,
    forward: bool,
    wrap: bool,
    count: usize,
) -> Option<(usize, usize)> {
    let mut at = from;
    at.col = at.col.min(doc.len(at.line));
    let mut found = None;
    for _ in 0..count.max(1) {
        let m = if pat.regex.as_str().contains("\\n") {
            find_whole(doc, pat, at, forward, wrap)
        } else {
            find_lines(doc, pat, at, forward, wrap)
        }?;
        at = doc.pos(m.0);
        found = Some(m);
    }
    found
}

/// Matches on one line as char columns.
fn line_matches(pat: &Pattern, line: &str) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    let mut chars = 0;
    let mut last_byte = 0;
    for m in pat.regex.find_iter(line) {
        chars += line[last_byte..m.start()].chars().count();
        let len = m.as_str().chars().count();
        out.push((chars, chars + len));
        chars += len;
        last_byte = m.end();
    }
    out
}

fn find_lines(doc: &Doc, pat: &Pattern, at: Pos, forward: bool, wrap: bool) -> Option<(usize, usize)> {
    let lines = doc.lines();
    let to_offsets =
        |line: usize, m: (usize, usize)| (doc.line_start(line) + m.0, doc.line_start(line) + m.1);
    for step in 0..=lines {
        let line = if forward { (at.line + step) % lines } else { (at.line + lines - step % lines) % lines };
        if step > 0 && !wrap && ((forward && line <= at.line) || (!forward && line >= at.line)) {
            return None;
        }
        let ms = line_matches(pat, &doc.line(line));
        let hit = if forward {
            if step == 0 {
                ms.into_iter().find(|m| m.0 > at.col)
            } else if step == lines {
                ms.into_iter().find(|m| m.0 <= at.col)
            } else {
                ms.into_iter().next()
            }
        } else if step == 0 {
            ms.into_iter().rev().find(|m| m.0 < at.col)
        } else if step == lines {
            ms.into_iter().rev().find(|m| m.0 >= at.col)
        } else {
            ms.into_iter().next_back()
        };
        if let Some(m) = hit {
            return Some(to_offsets(line, m));
        }
    }
    None
}

fn find_whole(doc: &Doc, pat: &Pattern, at: Pos, forward: bool, wrap: bool) -> Option<(usize, usize)> {
    let rope = doc.rope();
    let text = rope.to_string();
    let at = doc.offset(at);
    let starts: Vec<(usize, usize)> = pat
        .regex
        .find_iter(&text)
        .map(|m| (rope.byte_to_char(m.start()), rope.byte_to_char(m.end())))
        .collect();
    let next = if forward {
        starts.iter().find(|m| m.0 > at).or(if wrap { starts.first() } else { None })
    } else {
        starts.iter().rev().find(|m| m.0 < at).or(if wrap { starts.last() } else { None })
    };
    next.copied()
}

/// Vim's replacement string for `:s`: `&` and `\0` the match, `\1`–`\9` groups, `\r` / `\n` a
/// line break, `\t` a tab, `\u \l \U \L \e \E` case, `\&` and `\\` literal.
pub fn expand_replacement(rep: &str, caps: &regex::Captures) -> String {
    #[derive(Clone, Copy, PartialEq)]
    enum Case {
        None,
        Upper,
        Lower,
    }
    let mut out = String::new();
    let mut one: Case = Case::None;
    let mut all: Case = Case::None;
    let push = |out: &mut String, s: &str, one: &mut Case, all: Case| {
        for ch in s.chars() {
            let c = match (*one, all) {
                (Case::Upper, _) => {
                    *one = Case::None;
                    ch.to_uppercase().collect::<String>()
                }
                (Case::Lower, _) => {
                    *one = Case::None;
                    ch.to_lowercase().collect::<String>()
                }
                (_, Case::Upper) => ch.to_uppercase().collect(),
                (_, Case::Lower) => ch.to_lowercase().collect(),
                _ => ch.to_string(),
            };
            out.push_str(&c);
        }
    };
    let chars: Vec<char> = rep.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '&' {
            push(&mut out, caps.get(0).map_or("", |m| m.as_str()), &mut one, all);
        } else if c == '\\' && i + 1 < chars.len() {
            let e = chars[i + 1];
            i += 1;
            match e {
                '0'..='9' => {
                    let g = e as usize - '0' as usize;
                    push(&mut out, caps.get(g).map_or("", |m| m.as_str()), &mut one, all);
                }
                'r' | 'n' => out.push('\n'),
                't' => out.push('\t'),
                'u' => one = Case::Upper,
                'l' => one = Case::Lower,
                'U' => all = Case::Upper,
                'L' => all = Case::Lower,
                'e' | 'E' => {
                    all = Case::None;
                    one = Case::None;
                }
                other => push(&mut out, &other.to_string(), &mut one, all),
            }
        } else if c == '\r' {
            out.push('\n');
        } else {
            push(&mut out, &c.to_string(), &mut one, all);
        }
        i += 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rx(p: &str) -> String {
        translate(p).0
    }

    #[test]
    fn translates_vim_magic() {
        assert_eq!(rx(r"foo\(bar\)\+"), "foo(bar)+");
        assert_eq!(rx(r"a|b(c)"), r"a\|b\(c\)");
        assert_eq!(rx(r"\<word\>"), r"\bword\b");
        assert_eq!(rx(r"x\{2,3}"), "x{2,3}");
        assert_eq!(rx(r"x\{-1,}"), "x{1,}?");
        assert_eq!(rx(r"\v(a|b)+"), "(a|b)+");
        assert_eq!(rx(r"\Va.b"), r"a\.b");
        assert_eq!(rx(r"^\s*\d$"), r"^[ \t]*[0-9]$");
        assert_eq!(rx(r"[a-z]\.x"), r"[a-z]\.x");
        assert_eq!(rx("a$b"), r"a\$b");
        assert_eq!(translate(r"Foo\c").1, Some(true));
    }

    #[test]
    fn smartcase() {
        let p = compile("foo", true, true, true).expect("compiles");
        assert!(p.regex.is_match("FOO"));
        let p = compile("Foo", true, true, true).expect("compiles");
        assert!(!p.regex.is_match("foo"));
        let p = compile("Foo", true, true, false).expect("compiles");
        assert!(p.regex.is_match("foo"));
    }

    #[test]
    fn replacement() {
        let re = Regex::new("(a)(b)").expect("re");
        let caps = re.captures("ab").expect("caps");
        assert_eq!(expand_replacement(r"[&]\2\1\u\0x\Uyz\E!", &caps), "[ab]baAbxYZ!");
    }
}
