//! Normal and Visual mode keys into commands: `["x][count]cmd`, an operator then `[count]` and
//! a motion, a text object or the operator again (`dd`, `gUU`). A command is complete,
//! incomplete (more keys needed) or invalid; the engine keeps the keys until one of those.

use super::key::Key;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Op {
    Delete,
    Change,
    Yank,
    ShiftRight,
    ShiftLeft,
    Lower,
    Upper,
    Tilde,
    Join,
    JoinNoSpace,
}

impl Op {
    /// The keys that name the operator (its doubled form is `dd`, `gUU`, `g~~`).
    pub fn keys(self) -> &'static str {
        match self {
            Op::Delete => "d",
            Op::Change => "c",
            Op::Yank => "y",
            Op::ShiftRight => ">",
            Op::ShiftLeft => "<",
            Op::Lower => "gu",
            Op::Upper => "gU",
            Op::Tilde => "g~",
            Op::Join => "J",
            Op::JoinNoSpace => "gJ",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Motion {
    Left,
    Right,
    /// Backspace / Space: like h / l but across lines (`whichwrap=b,s`).
    LeftWrap,
    RightWrap,
    Up,
    Down,
    /// `+`, Enter, `-`: up / down to the first non-blank.
    DownFirst,
    UpFirst,
    /// `_`: count-1 lines down, first non-blank.
    LineFirst,
    WordFwd(bool),
    WordBack(bool),
    WordEnd(bool),
    WordEndBack(bool),
    LineStart,
    FirstNonBlank,
    LineEnd,
    LastNonBlank,
    /// `G` (no count: last line), `gg` (no count: first line).
    GotoLine(bool),
    Column,
    Find {
        c: char,
        forward: bool,
        till: bool,
    },
    RepeatFind(bool),
    MatchPair,
    ParaFwd,
    ParaBack,
    SentFwd,
    SentBack,
    ScreenTop,
    ScreenMiddle,
    ScreenBottom,
    /// `/pat` or `?pat`; the pattern comes from the command line.
    Search {
        pattern: String,
        forward: bool,
    },
    SearchNext(bool),
    /// `*`, `#`, `g*`, `g#`.
    Star {
        forward: bool,
        whole: bool,
    },
    Mark {
        name: char,
        exact: bool,
    },
    DisplayDown,
    DisplayUp,
    /// `[(`, `[{`, `])`, `]}`.
    Unmatched(char),
}

impl Motion {
    pub fn is_jump(&self) -> bool {
        matches!(
            self,
            Motion::GotoLine(_)
                | Motion::MatchPair
                | Motion::ParaFwd
                | Motion::ParaBack
                | Motion::SentFwd
                | Motion::SentBack
                | Motion::ScreenTop
                | Motion::ScreenMiddle
                | Motion::ScreenBottom
                | Motion::Search { .. }
                | Motion::SearchNext(_)
                | Motion::Star { .. }
                | Motion::Mark { .. }
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Object {
    Word(bool),
    Sentence,
    Paragraph,
    Quote(char),
    Block(char, char),
    Link,
    Emphasis,
    Code,
    /// `it` / `at`: an HTML / XML tag block.
    Tag,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Target {
    Motion(Motion),
    Object {
        object: Object,
        include: bool,
    },
    /// The operator doubled: `dd`, `cc`, `yy`, `>>`, `guu`.
    Line,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Force {
    Char,
    Line,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    Move(Motion),
    Operate {
        op: Op,
        force: Option<Force>,
        target: Target,
    },
    /// `x X D C Y s S`: shorthands kept apart because `.` and the registers treat them as
    /// the operator they stand for.
    DeleteChar,
    DeleteCharBack,
    DeleteToEnd,
    ChangeToEnd,
    YankLine,
    SubstChar,
    SubstLine,
    Put {
        before: bool,
        cursor_after: bool,
        indent: bool,
    },
    Join(bool),
    ToggleCase,
    Replace(char),
    Insert(InsertCmd),
    /// `gR` (vim's `R`): Replace mode.
    ReplaceMode,
    Undo,
    Redo,
    Dot,
    Record(Option<char>),
    Play(char),
    SetMark(char),
    Visual(VisualMode),
    Reselect,
    /// `o` (`O`: in block mode, the other corner on the same line) in Visual mode.
    SwapEnds(bool),
    Increment(bool),
    JumpOlder,
    JumpNewer,
    Scroll(Scroll),
    CmdLine(char),
    RepeatSubstitute,
    /// Keys the engine leaves to the app (raven's Shift commands, folds, links).
    App(AppKey),
    Cancel,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InsertCmd {
    Before,
    After,
    LineStart,
    LineStartCol0,
    LineEnd,
    OpenBelow,
    OpenAbove,
    LastInsert,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VisualMode {
    Char,
    Line,
    Block,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Scroll {
    HalfDown,
    HalfUp,
    PageDown,
    PageUp,
    LineDown,
    LineUp,
    CursorTop(bool),
    CursorMiddle(bool),
    CursorBottom(bool),
}

/// Keys the engine recognises but the app carries out (V5 wires them).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AppKey {
    /// `R` (Shift+R) or `:refine`: refine the note, or the Visual selection.
    Refine,
    /// `K`: peek at the link or picture under the cursor.
    Peek,
    /// `Q` and `-`: back to the previous page.
    Back,
    /// `gd`: follow the link under the cursor.
    FollowLink,
    /// `gr`: backlinks.
    Backlinks,
    /// `gx`: open the URL under the cursor.
    OpenUrl,
    /// `Ctrl-L`: toggle the task checkbox.
    ToggleTask,
    /// `Ctrl-^`: the previous note.
    AlternateNote,
    /// `ZZ` (write and close) / `ZQ` (close, dropping changes).
    WriteQuit,
    QuitDiscard,
    /// `za zo zc zA zR zM`.
    Fold(char),
    /// `?` in normal mode: the page's keys.
    Help,
    /// `S` (Shift+S): the note's share settings (owner 2026-11-16).
    Share,
}

/// Raven gives Shift+R to refine (plan D8, owner question 5); vim's Replace mode is `gR`.
/// Flip this one constant to give `R` back to vim.
pub const SHIFT_R_IS_REFINE: bool = true;

/// Raven gives Shift+S to the share settings (owner 2026-11-16, as `R` refine and `M` the
/// graph); vim's `S` is the same as `cc`, which stays. Flip this one constant to give `S` back.
pub const SHIFT_S_IS_SHARE: bool = true;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Cmd {
    pub reg: Option<char>,
    pub count: Option<usize>,
    pub action: Action,
    /// The command's keys with the counts and register left out (`.` puts its own back).
    pub keys: Vec<Key>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Parse {
    More,
    Invalid,
    Done(Cmd),
    /// `/`, `?` or `:` after an operator (or as a motion): the engine opens the command line
    /// and finishes the command with the pattern.
    NeedLine {
        prefix: Cmd,
        kind: char,
    },
}

struct Reader<'a> {
    keys: &'a [Key],
    i: usize,
}

impl Reader<'_> {
    fn peek(&self) -> Option<Key> {
        self.keys.get(self.i).copied()
    }
    fn next(&mut self) -> Option<Key> {
        let k = self.peek()?;
        self.i += 1;
        Some(k)
    }
    fn count(&mut self) -> Option<usize> {
        let mut n: Option<usize> = None;
        while let Some(Key::Char(c)) = self.peek() {
            if !c.is_ascii_digit() || (c == '0' && n.is_none()) {
                break;
            }
            n = Some(
                n.unwrap_or(0).saturating_mul(10).saturating_add(c as usize - '0' as usize).min(99_999_999),
            );
            self.i += 1;
        }
        n
    }
}

fn mul(a: Option<usize>, b: Option<usize>) -> Option<usize> {
    match (a, b) {
        (None, None) => None,
        (a, b) => Some(a.unwrap_or(1).saturating_mul(b.unwrap_or(1)).min(99_999_999)),
    }
}

enum Step<T> {
    More,
    Invalid,
    Got(T),
}

/// A motion starting at the reader. `visual_or_op`: text objects are allowed.
fn motion(r: &mut Reader) -> Step<Motion> {
    let Some(k) = r.next() else { return Step::More };
    let m = match k {
        Key::Char('h') | Key::Left => Motion::Left,
        Key::Char('l') | Key::Right => Motion::Right,
        Key::Backspace => Motion::LeftWrap,
        Key::Char(' ') => Motion::RightWrap,
        Key::Char('j') | Key::Down | Key::Ctrl('n') | Key::Ctrl('j') => Motion::Down,
        Key::Char('k') | Key::Up | Key::Ctrl('p') => Motion::Up,
        Key::Char('+') | Key::Enter => Motion::DownFirst,
        Key::Char('-') => Motion::UpFirst,
        Key::Char('_') => Motion::LineFirst,
        Key::Char('w') => Motion::WordFwd(false),
        Key::Char('W') => Motion::WordFwd(true),
        Key::Char('b') => Motion::WordBack(false),
        Key::Char('B') => Motion::WordBack(true),
        Key::Char('e') => Motion::WordEnd(false),
        Key::Char('E') => Motion::WordEnd(true),
        Key::Char('0') | Key::Home => Motion::LineStart,
        Key::Char('^') => Motion::FirstNonBlank,
        Key::Char('$') | Key::End => Motion::LineEnd,
        Key::Char('G') => Motion::GotoLine(false),
        Key::Char('|') => Motion::Column,
        Key::Char('%') => Motion::MatchPair,
        Key::Char('}') => Motion::ParaFwd,
        Key::Char('{') => Motion::ParaBack,
        Key::Char(')') => Motion::SentFwd,
        Key::Char('(') => Motion::SentBack,
        Key::Char('H') => Motion::ScreenTop,
        Key::Char('M') => Motion::ScreenMiddle,
        Key::Char('L') => Motion::ScreenBottom,
        Key::Char('n') => Motion::SearchNext(true),
        Key::Char('N') => Motion::SearchNext(false),
        Key::Char('*') => Motion::Star { forward: true, whole: true },
        Key::Char('#') => Motion::Star { forward: false, whole: true },
        Key::Char(';') => Motion::RepeatFind(true),
        Key::Char(',') => Motion::RepeatFind(false),
        Key::Char(c @ ('f' | 'F' | 't' | 'T')) => match r.next() {
            None => return Step::More,
            Some(Key::Char(ch)) => {
                Motion::Find { c: ch, forward: c == 'f' || c == 't', till: c == 't' || c == 'T' }
            }
            Some(Key::Tab) => {
                Motion::Find { c: '\t', forward: c == 'f' || c == 't', till: c == 't' || c == 'T' }
            }
            Some(_) => return Step::Invalid,
        },
        Key::Char(c @ ('\'' | '`')) => match r.next() {
            None => return Step::More,
            Some(Key::Char(name)) => Motion::Mark { name, exact: c == '`' },
            Some(_) => return Step::Invalid,
        },
        Key::Char('g') => match r.next() {
            None => return Step::More,
            Some(Key::Char('g')) => Motion::GotoLine(true),
            Some(Key::Char('e')) => Motion::WordEndBack(false),
            Some(Key::Char('E')) => Motion::WordEndBack(true),
            Some(Key::Char('_')) => Motion::LastNonBlank,
            Some(Key::Char('j')) | Some(Key::Down) => Motion::DisplayDown,
            Some(Key::Char('k')) | Some(Key::Up) => Motion::DisplayUp,
            Some(Key::Char('0')) | Some(Key::Home) => Motion::LineStart,
            Some(Key::Char('^')) => Motion::FirstNonBlank,
            Some(Key::Char('$')) | Some(Key::End) => Motion::LineEnd,
            Some(Key::Char('*')) => Motion::Star { forward: true, whole: false },
            Some(Key::Char('#')) => Motion::Star { forward: false, whole: false },
            Some(Key::Char(c @ ('\'' | '`'))) => match r.next() {
                None => return Step::More,
                Some(Key::Char(name)) => Motion::Mark { name, exact: c == '`' },
                Some(_) => return Step::Invalid,
            },
            Some(_) => return Step::Invalid,
        },
        Key::Char(b @ ('[' | ']')) => match r.next() {
            None => return Step::More,
            Some(Key::Char(c)) if b == '[' && (c == '(' || c == '{') => Motion::Unmatched(c),
            Some(Key::Char(c)) if b == ']' && (c == ')' || c == '}') => Motion::Unmatched(c),
            Some(_) => return Step::Invalid,
        },
        _ => return Step::Invalid,
    };
    Step::Got(m)
}

fn object(r: &mut Reader) -> Step<(Object, bool)> {
    let Some(Key::Char(ia)) = r.next() else { return Step::Invalid };
    let include = ia == 'a';
    let Some(k) = r.next() else { return Step::More };
    let Key::Char(c) = k else { return Step::Invalid };
    let o = match c {
        'w' => Object::Word(false),
        'W' => Object::Word(true),
        's' => Object::Sentence,
        'p' => Object::Paragraph,
        '"' | '\'' | '`' => Object::Quote(c),
        '(' | ')' | 'b' => Object::Block('(', ')'),
        '[' | ']' => Object::Block('[', ']'),
        '{' | '}' | 'B' => Object::Block('{', '}'),
        '<' | '>' => Object::Block('<', '>'),
        'l' => Object::Link,
        '*' | '_' => Object::Emphasis,
        'c' => Object::Code,
        't' => Object::Tag,
        _ => return Step::Invalid,
    };
    Step::Got((o, include))
}

fn operator(r: &mut Reader) -> Option<Op> {
    let save = r.i;
    let op = match r.next()? {
        Key::Char('d') => Op::Delete,
        Key::Char('c') => Op::Change,
        Key::Char('y') => Op::Yank,
        Key::Char('>') => Op::ShiftRight,
        Key::Char('<') => Op::ShiftLeft,
        Key::Char('g') => match r.next() {
            Some(Key::Char('u')) => Op::Lower,
            Some(Key::Char('U')) => Op::Upper,
            Some(Key::Char('~')) => Op::Tilde,
            _ => {
                r.i = save;
                return None;
            }
        },
        _ => {
            r.i = save;
            return None;
        }
    };
    Some(op)
}

fn keys_of(keys: &[Key]) -> Vec<Key> {
    keys.to_vec()
}

/// Reads the register and count prefix: `"a2`, `2"a`, `"a`.
fn prefix(r: &mut Reader) -> Result<(Option<char>, Option<usize>), bool> {
    let mut reg = None;
    let mut count = None;
    loop {
        if let Some(n) = r.count() {
            count = mul(count, Some(n));
            continue;
        }
        if r.peek() == Some(Key::Char('"')) {
            r.next();
            match r.next() {
                None => return Err(true),
                Some(Key::Char(c)) if c.is_ascii_alphanumeric() || "\"-_+*/.:".contains(c) => reg = Some(c),
                Some(_) => return Err(false),
            }
            continue;
        }
        break;
    }
    Ok((reg, count))
}

/// Parses normal-mode keys.
pub fn parse_normal(keys: &[Key]) -> Parse {
    parse(keys, false)
}

/// Parses Visual-mode keys: operators apply to the selection at once.
pub fn parse_visual(keys: &[Key]) -> Parse {
    parse(keys, true)
}

fn parse(keys: &[Key], visual: bool) -> Parse {
    let mut r = Reader { keys, i: 0 };
    let (reg, count) = match prefix(&mut r) {
        Ok(p) => p,
        Err(true) => return Parse::More,
        Err(false) => return Parse::Invalid,
    };
    let start = r.i;
    let done = |action: Action, r: &Reader, count: Option<usize>| {
        Parse::Done(Cmd { reg, count, action, keys: keys_of(&r.keys[start..r.i]) })
    };
    let Some(first) = r.peek() else { return Parse::More };

    if visual {
        if let Some(a) = visual_action(&mut r) {
            return match a {
                Step::More => Parse::More,
                Step::Invalid => Parse::Invalid,
                Step::Got(a) => done(a, &r, count),
            };
        }
        r.i = start;
        if matches!(first, Key::Char('i') | Key::Char('a')) {
            return match object(&mut r) {
                Step::More => Parse::More,
                Step::Invalid => Parse::Invalid,
                Step::Got((object, include)) => done(
                    Action::Operate { op: Op::Yank, force: None, target: Target::Object { object, include } },
                    &r,
                    count,
                ),
            };
        }
    }

    // An operator, then [count] and a motion, an object or the operator again.
    if !visual && let Some(op) = operator(&mut r) {
        let op_end = r.i;
        let count2 = r.count();
        let total = mul(count, count2);
        let mut force = None;
        match r.peek() {
            Some(Key::Char('v')) => {
                r.next();
                force = Some(Force::Char);
            }
            Some(Key::Char('V')) => {
                r.next();
                force = Some(Force::Line);
            }
            _ => {}
        }
        let Some(k) = r.peek() else { return Parse::More };
        // The operator doubled.
        let op_keys = op.keys();
        let last = op_keys.chars().last().expect("op key");
        let doubled = match k {
            Key::Char(c) if c == last && op_keys.len() == 1 => true,
            Key::Char(c) if op_keys.len() == 2 && c == last => true,
            // `gUgU`, `g~g~`, `gugu`; `gUgg` and `gUge` are the operator and a g-motion.
            Key::Char('g') if op_keys.len() == 2 => match keys.get(r.i + 1) {
                None => return Parse::More,
                Some(Key::Char(d)) if *d == last => {
                    r.next();
                    true
                }
                _ => false,
            },
            _ => false,
        };
        let mut cmd_keys: Vec<Key> = keys[start..op_end].to_vec();
        if let Some(f) = force {
            cmd_keys.push(Key::Char(if f == Force::Char { 'v' } else { 'V' }));
        }
        if doubled {
            r.next();
            cmd_keys.extend(op_keys.chars().skip(op_keys.len() - 1).map(Key::Char));
            return Parse::Done(Cmd {
                reg,
                count: total,
                action: Action::Operate { op, force, target: Target::Line },
                keys: cmd_keys,
            });
        }
        if matches!(k, Key::Char('/') | Key::Char('?')) {
            r.next();
            let kind = if k == Key::Char('/') { '/' } else { '?' };
            cmd_keys.push(k);
            return Parse::NeedLine {
                prefix: Cmd {
                    reg,
                    count: total,
                    action: Action::Operate {
                        op,
                        force,
                        target: Target::Motion(Motion::Search {
                            pattern: String::new(),
                            forward: kind == '/',
                        }),
                    },
                    keys: cmd_keys,
                },
                kind,
            };
        }
        let target_start = r.i;
        if matches!(k, Key::Char('i') | Key::Char('a')) {
            return match object(&mut r) {
                Step::More => Parse::More,
                Step::Invalid => Parse::Invalid,
                Step::Got((object, include)) => {
                    cmd_keys.extend_from_slice(&keys[target_start..r.i]);
                    Parse::Done(Cmd {
                        reg,
                        count: total,
                        action: Action::Operate { op, force, target: Target::Object { object, include } },
                        keys: cmd_keys,
                    })
                }
            };
        }
        return match motion(&mut r) {
            Step::More => Parse::More,
            Step::Invalid => Parse::Invalid,
            Step::Got(m) => {
                cmd_keys.extend_from_slice(&keys[target_start..r.i]);
                Parse::Done(Cmd {
                    reg,
                    count: total,
                    action: Action::Operate { op, force, target: Target::Motion(m) },
                    keys: cmd_keys,
                })
            }
        };
    }
    r.i = start;

    if !visual && let Some(a) = normal_action(&mut r) {
        return match a {
            Step::More => Parse::More,
            Step::Invalid => Parse::Invalid,
            Step::Got(a) => done(a, &r, count),
        };
    }
    r.i = start;
    if matches!(first, Key::Char('/') | Key::Char('?')) {
        r.next();
        let kind = if first == Key::Char('/') { '/' } else { '?' };
        return Parse::NeedLine {
            prefix: Cmd {
                reg,
                count,
                action: Action::Move(Motion::Search { pattern: String::new(), forward: kind == '/' }),
                keys: vec![first],
            },
            kind,
        };
    }
    match motion(&mut r) {
        Step::More => Parse::More,
        Step::Invalid => Parse::Invalid,
        Step::Got(m) => done(Action::Move(m), &r, count),
    }
}

/// Commands that exist in both modes or only in normal mode. `None`: not one of them.
fn normal_action(r: &mut Reader) -> Option<Step<Action>> {
    let k = r.next()?;
    let a = match k {
        Key::Char('x') | Key::Delete => Action::DeleteChar,
        Key::Char('X') => Action::DeleteCharBack,
        Key::Char('D') => Action::DeleteToEnd,
        Key::Char('C') => Action::ChangeToEnd,
        Key::Char('Y') => Action::YankLine,
        Key::Char('s') => Action::SubstChar,
        Key::Char('S') if SHIFT_S_IS_SHARE => Action::App(AppKey::Share),
        Key::Char('S') => Action::SubstLine,
        Key::Char('p') => Action::Put { before: false, cursor_after: false, indent: false },
        Key::Char('P') => Action::Put { before: true, cursor_after: false, indent: false },
        Key::Char('J') => Action::Join(true),
        Key::Char('~') => Action::ToggleCase,
        Key::Char('r') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char(c)) => Action::Replace(c),
            Some(Key::Enter) => Action::Replace('\n'),
            Some(Key::Tab) => Action::Replace('\t'),
            Some(_) => Action::Cancel,
        },
        Key::Char('i') => Action::Insert(InsertCmd::Before),
        Key::Char('a') => Action::Insert(InsertCmd::After),
        Key::Char('I') => Action::Insert(InsertCmd::LineStart),
        Key::Char('A') => Action::Insert(InsertCmd::LineEnd),
        Key::Char('o') => Action::Insert(InsertCmd::OpenBelow),
        Key::Char('O') => Action::Insert(InsertCmd::OpenAbove),
        Key::Char('R') => {
            if SHIFT_R_IS_REFINE {
                Action::App(AppKey::Refine)
            } else {
                Action::ReplaceMode
            }
        }
        Key::Char('u') | Key::Ctrl('z') => Action::Undo,
        Key::Ctrl('r') => Action::Redo,
        Key::Char('.') => Action::Dot,
        Key::Char('q') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char(c)) if c.is_ascii_alphanumeric() || c == '"' => Action::Record(Some(c)),
            Some(_) => return Some(Step::Invalid),
        },
        Key::Char('@') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char(c)) if c.is_ascii_alphanumeric() || c == '@' || c == '"' || c == ':' => {
                Action::Play(c)
            }
            Some(_) => return Some(Step::Invalid),
        },
        Key::Char('m') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char(c)) if c.is_ascii_alphabetic() || "'`[]<>".contains(c) => Action::SetMark(c),
            Some(_) => return Some(Step::Invalid),
        },
        Key::Char('v') => Action::Visual(VisualMode::Char),
        Key::Char('V') => Action::Visual(VisualMode::Line),
        Key::Ctrl('v') => Action::Visual(VisualMode::Block),
        Key::Ctrl('a') => Action::Increment(true),
        Key::Ctrl('x') => Action::Increment(false),
        Key::Ctrl('o') => Action::JumpOlder,
        Key::Tab => Action::JumpNewer,
        Key::Ctrl('d') => Action::Scroll(Scroll::HalfDown),
        Key::Ctrl('u') => Action::Scroll(Scroll::HalfUp),
        Key::Ctrl('f') | Key::PageDown => Action::Scroll(Scroll::PageDown),
        Key::Ctrl('b') | Key::PageUp => Action::Scroll(Scroll::PageUp),
        Key::Ctrl('e') => Action::Scroll(Scroll::LineDown),
        Key::Ctrl('y') => Action::Scroll(Scroll::LineUp),
        Key::Char(':') => Action::CmdLine(':'),
        Key::Char('&') => Action::RepeatSubstitute,
        Key::Char('K') => Action::App(AppKey::Peek),
        Key::Char('Q') => Action::App(AppKey::Back),
        Key::Ctrl('l') => Action::App(AppKey::ToggleTask),
        Key::Ctrl('^') | Key::Ctrl('6') => Action::App(AppKey::AlternateNote),
        Key::Esc => Action::Cancel,
        Key::Char('Z') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char('Z')) => Action::App(AppKey::WriteQuit),
            Some(Key::Char('Q')) => Action::App(AppKey::QuitDiscard),
            Some(_) => return Some(Step::Invalid),
        },
        Key::Char('z') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char('t')) => Action::Scroll(Scroll::CursorTop(false)),
            Some(Key::Enter) => Action::Scroll(Scroll::CursorTop(true)),
            Some(Key::Char('z')) => Action::Scroll(Scroll::CursorMiddle(false)),
            Some(Key::Char('.')) => Action::Scroll(Scroll::CursorMiddle(true)),
            Some(Key::Char('b')) => Action::Scroll(Scroll::CursorBottom(false)),
            Some(Key::Char('-')) => Action::Scroll(Scroll::CursorBottom(true)),
            Some(Key::Char(c @ ('a' | 'o' | 'c' | 'A' | 'O' | 'C' | 'R' | 'M'))) => {
                Action::App(AppKey::Fold(c))
            }
            Some(_) => return Some(Step::Invalid),
        },
        Key::Char(']') | Key::Char('[') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char('p')) => {
                Action::Put { before: k == Key::Char('['), cursor_after: false, indent: true }
            }
            Some(Key::Char('P')) => Action::Put { before: true, cursor_after: false, indent: true },
            Some(_) => return None,
        },
        Key::Char('g') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char('J')) => Action::Join(false),
            Some(Key::Char('i')) => Action::Insert(InsertCmd::LastInsert),
            Some(Key::Char('I')) => Action::Insert(InsertCmd::LineStartCol0),
            Some(Key::Char('v')) => Action::Reselect,
            Some(Key::Char('p')) => Action::Put { before: false, cursor_after: true, indent: false },
            Some(Key::Char('P')) => Action::Put { before: true, cursor_after: true, indent: false },
            Some(Key::Char('R')) => Action::ReplaceMode,
            Some(Key::Char('d')) => Action::App(AppKey::FollowLink),
            Some(Key::Char('r')) => Action::App(AppKey::Backlinks),
            Some(Key::Char('x')) => Action::App(AppKey::OpenUrl),
            Some(Key::Char('&')) => Action::RepeatSubstitute,
            Some(_) => return None,
        },
        _ => return None,
    };
    Some(Step::Got(a))
}

/// Visual-mode commands (motions and objects are handled by the caller).
fn visual_action(r: &mut Reader) -> Option<Step<Action>> {
    let k = r.next()?;
    let op = |op: Op| Action::Operate { op, force: None, target: Target::Line };
    let a = match k {
        Key::Char('d') | Key::Char('x') | Key::Delete => op(Op::Delete),
        Key::Char('X') | Key::Char('D') => Action::DeleteToEnd,
        Key::Char('c') | Key::Char('s') => op(Op::Change),
        Key::Char('C') | Key::Char('S') => Action::ChangeToEnd,
        Key::Char('y') => op(Op::Yank),
        Key::Char('Y') => Action::YankLine,
        Key::Char('>') => op(Op::ShiftRight),
        Key::Char('<') => op(Op::ShiftLeft),
        Key::Char('~') => op(Op::Tilde),
        Key::Char('u') => op(Op::Lower),
        Key::Char('U') => op(Op::Upper),
        Key::Char('J') => op(Op::Join),
        Key::Char('r') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char(c)) => Action::Replace(c),
            Some(Key::Enter) => Action::Replace('\n'),
            Some(_) => Action::Cancel,
        },
        Key::Char('p') => Action::Put { before: false, cursor_after: false, indent: false },
        Key::Char('P') => Action::Put { before: true, cursor_after: false, indent: false },
        Key::Char('o') => Action::SwapEnds(false),
        Key::Char('O') => Action::SwapEnds(true),
        Key::Char('v') => Action::Visual(VisualMode::Char),
        Key::Char('V') => Action::Visual(VisualMode::Line),
        Key::Ctrl('v') => Action::Visual(VisualMode::Block),
        Key::Char('I') => Action::Insert(InsertCmd::LineStart),
        Key::Char('A') => Action::Insert(InsertCmd::LineEnd),
        Key::Char(':') => Action::CmdLine(':'),
        Key::Char('R') if SHIFT_R_IS_REFINE => Action::App(AppKey::Refine),
        Key::Ctrl('a') => Action::Increment(true),
        Key::Ctrl('x') => Action::Increment(false),
        Key::Esc | Key::Ctrl('c') => Action::Cancel,
        Key::Ctrl('d') => Action::Scroll(Scroll::HalfDown),
        Key::Ctrl('u') => Action::Scroll(Scroll::HalfUp),
        Key::Ctrl('f') => Action::Scroll(Scroll::PageDown),
        Key::Ctrl('b') => Action::Scroll(Scroll::PageUp),
        Key::Ctrl('e') => Action::Scroll(Scroll::LineDown),
        Key::Ctrl('y') => Action::Scroll(Scroll::LineUp),
        Key::Char('g') => match r.next() {
            None => return Some(Step::More),
            Some(Key::Char('J')) => op(Op::JoinNoSpace),
            Some(Key::Char('v')) => Action::Reselect,
            Some(Key::Char('u')) => op(Op::Lower),
            Some(Key::Char('U')) => op(Op::Upper),
            Some(Key::Char('~')) => op(Op::Tilde),
            _ => return None,
        },
        _ => return None,
    };
    Some(Step::Got(a))
}
