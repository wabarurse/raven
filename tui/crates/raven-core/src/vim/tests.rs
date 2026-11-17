//! Unit tests beyond the golden: undo grouping as transactions (the owner hit broken undo before,
//! so every way of making a change is checked to undo and redo as exactly one step), the clipboard,
//! the effects the editor page acts on, the viewport keys, and the keystroke budget.

use std::cell::RefCell;
use std::rc::Rc;
use std::time::Instant;

use ropey::Rope;

use super::*;

/// A [`TextBuffer`] that also records the groups of the transactions it was handed.
#[derive(Default)]
struct Recording {
    inner: TextBuffer,
    groups: Vec<Group>,
}

impl Recording {
    fn new(text: &str) -> Self {
        Self { inner: TextBuffer::new(text), groups: Vec::new() }
    }
    fn text(&self) -> String {
        self.inner.text()
    }
    fn steps(&self) -> usize {
        self.inner.undo_depth()
    }
}

impl Buffer for Recording {
    fn rope(&self) -> &Rope {
        self.inner.rope()
    }
    fn apply(&mut self, tx: Transaction) {
        self.groups.push(tx.group);
        self.inner.apply(tx);
    }
    fn undo(&mut self) -> Option<Undone> {
        self.inner.undo()
    }
    fn redo(&mut self) -> Option<Undone> {
        self.inner.redo()
    }
}

fn setup(text: &str) -> (Recording, Vim) {
    (Recording::new(text), Vim::default())
}

fn keys(vim: &mut Vim, buf: &mut Recording, k: &str) -> Vec<Effect> {
    vim.feed_keys(buf, &parse_keys(k))
}

/// Runs `k` after `setup_keys` and checks it made exactly one undo step: `u` gives back the
/// text before it, `Ctrl-R` the text after it.
fn one_step(text: &str, setup_keys: &str, k: &str) {
    let (mut buf, mut vim) = setup(text);
    keys(&mut vim, &mut buf, setup_keys);
    let before = buf.text();
    let steps = buf.steps();
    keys(&mut vim, &mut buf, k);
    let after = buf.text();
    assert_ne!(before, after, "{k:?} changed nothing");
    assert_eq!(buf.steps(), steps + 1, "{k:?} after {setup_keys:?} should be one undo step");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), before, "u after {k:?}");
    keys(&mut vim, &mut buf, "<C-r>");
    assert_eq!(buf.text(), after, "<C-r> after u after {k:?}");
}

#[test]
fn every_kind_of_change_is_one_undo_step() {
    let text = "alpha beta gamma\n  delta epsilon\nzeta eta theta 7\n\niota (kappa) \"lambda\"\nmu";
    for k in [
        "x",
        "5x",
        "dw",
        "d3w",
        "dd",
        "3dd",
        "dG",
        "D",
        "cwnew<Esc>",
        "ccwhole line<Esc>",
        "Cend<Esc>",
        "ifoo<Esc>",
        "ifoo<CR>bar<CR>baz<Esc>",
        "Aappended<Esc>",
        "oopened<Esc>",
        "Oabove<Esc>",
        "3ix<Esc>",
        "3oline<Esc>",
        "yyp",
        "yy5p",
        "ywP",
        "J",
        "4J",
        "gJ",
        ">>",
        "3>>",
        "j<<",
        "gUiw",
        "g~~",
        "gUap",
        "~",
        "rX",
        "3rX",
        "r<CR>",
        "jj<C-a>",
        "vjd",
        "Vjjd",
        "vjc!<Esc>",
        "<C-v>jjIx<Esc>",
        "<C-v>jjAx<Esc>",
        "<C-v>jjld",
        "vj>",
        "vjU",
        "yiwwviwp",
        ":s/a/A/g<CR>",
        ":%s/a/A/g<CR>",
        ":%s/a/x\\ry/g<CR>",
        ":2,3d<CR>",
        ":1m$<CR>",
        ":%norm Ax<CR>",
        "gRover<Esc>",
        "4jda(",
        "4jci\"new<Esc>",
        "dap",
    ] {
        one_step(text, "", k);
    }
}

#[test]
fn an_insert_session_is_one_step_whatever_is_typed() {
    one_step("abc", "", "ione<BS><BS>ly two<C-w>three<CR>four<C-u>five<Esc>");
    // Each new insert is its own step.
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "ia<Esc>ib<Esc>ic<Esc>");
    assert_eq!(buf.text(), "cbaabc");
    assert_eq!(buf.steps(), 3);
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), "baabc");
    keys(&mut vim, &mut buf, "uu");
    assert_eq!(buf.text(), "abc");
    keys(&mut vim, &mut buf, "3<C-r>");
    assert_eq!(buf.text(), "cbaabc");
}

#[test]
fn transactions_open_a_step_only_at_a_new_command() {
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "ixyz<Esc>");
    assert_eq!(buf.groups, vec![Group::New, Group::Join, Group::Join]);
    buf.groups.clear();
    keys(&mut vim, &mut buf, "x");
    assert_eq!(buf.groups, vec![Group::New]);
    buf.groups.clear();
    keys(&mut vim, &mut buf, "ofoo<Esc>");
    assert_eq!(buf.groups[0], Group::New);
    assert!(buf.groups[1..].iter().all(|g| *g == Group::Join));
}

#[test]
fn dot_is_one_step_and_undo_after_it_takes_back_only_the_repeat() {
    let (mut buf, mut vim) = setup("a b c d e f");
    keys(&mut vim, &mut buf, "dw");
    let after_first = buf.text();
    keys(&mut vim, &mut buf, ".");
    assert_eq!(buf.text(), "c d e f");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), after_first);
    keys(&mut vim, &mut buf, "3.");
    assert_eq!(buf.text(), "e f");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), after_first);
    one_step("one\ntwo", "A!<Esc>j", ".");
    one_step("one two", "cwX<Esc>w", ".");
    one_step("one two three", "3x", ".");
    one_step("a\nb\nc\nd", "Vjd", ".");
}

#[test]
fn a_macro_run_is_one_step() {
    // Several commands and an insert session in one macro.
    let (mut buf, mut vim) = setup("item 1\nitem 2\nitem 3\nitem 4");
    keys(&mut vim, &mut buf, "qaA!<Esc>0x<C-a>jq");
    let recorded = buf.text();
    assert_eq!(recorded, "tem 2!\nitem 2\nitem 3\nitem 4");
    let steps = buf.steps();
    keys(&mut vim, &mut buf, "2@a");
    assert_eq!(buf.text(), "tem 2!\ntem 3!\ntem 4!\nitem 4");
    assert_eq!(buf.steps(), steps + 1);
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), recorded);
    keys(&mut vim, &mut buf, "<C-r>");
    assert_eq!(buf.text(), "tem 2!\ntem 3!\ntem 4!\nitem 4");
    keys(&mut vim, &mut buf, "u@@");
    assert_eq!(buf.steps(), steps + 1);
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), recorded);
}

#[test]
fn undo_and_redo_take_counts_and_stop_at_the_ends() {
    let (mut buf, mut vim) = setup("abcdef");
    keys(&mut vim, &mut buf, "xxxx");
    assert_eq!(buf.text(), "ef");
    keys(&mut vim, &mut buf, "3u");
    assert_eq!(buf.text(), "bcdef");
    keys(&mut vim, &mut buf, "2<C-r>");
    assert_eq!(buf.text(), "def");
    let effects = keys(&mut vim, &mut buf, "10u");
    assert_eq!(buf.text(), "abcdef");
    assert!(effects.is_empty(), "undoing some of 10 is not an error");
    let effects = keys(&mut vim, &mut buf, "u");
    assert!(effects.contains(&Effect::Bell));
    assert!(effects.contains(&Effect::Message("Already at oldest change".into())));
    keys(&mut vim, &mut buf, "99<C-r>");
    assert_eq!(buf.text(), "ef");
    let effects = keys(&mut vim, &mut buf, "<C-r>");
    assert!(effects.contains(&Effect::Message("Already at newest change".into())));
    // A new change drops what could be redone.
    keys(&mut vim, &mut buf, "uX");
    let after = buf.text();
    keys(&mut vim, &mut buf, "<C-r>");
    assert_eq!(buf.text(), after);
}

#[test]
fn ctrl_z_undoes_in_normal_mode_and_the_insert_run_in_insert_mode() {
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "x<C-z>");
    assert_eq!(buf.text(), "abc");
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "Afoo<C-z>");
    assert_eq!(buf.text(), "abc");
    assert_eq!(vim.mode(), ModeView::Insert);
    keys(&mut vim, &mut buf, "<C-y>");
    assert_eq!(buf.text(), "abcfoo");
    keys(&mut vim, &mut buf, "<C-z>bar<Esc>");
    assert_eq!(buf.text(), "abcbar");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), "abc");
}

#[test]
fn cursor_keys_in_insert_mode_split_the_undo_step() {
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "ix<Left>y<Esc>");
    assert_eq!(buf.text(), "yxabc");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), "xabc");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), "abc");
}

/// Long pseudo-random sessions: after every command the text is recorded against the undo depth;
/// then `u` walks back through exactly those texts and `Ctrl-R` forward again.
#[test]
fn long_sessions_undo_and_redo_step_by_step() {
    let commands = [
        "x",
        "dw",
        "dd",
        "p",
        "P",
        "ifoo<Esc>",
        "Abar<Esc>",
        "o<Esc>",
        "ox y<Esc>",
        "J",
        ">>",
        "<<",
        "~",
        "rZ",
        "w",
        "b",
        "j",
        "k",
        "G",
        "gg",
        "e",
        "cwq<Esc>",
        "yyp",
        "3x",
        ".",
        "u",
        "<C-r>",
        "gUiw",
        "vjd",
        "Vy",
        "<C-a>",
        "D",
        "$",
        "0",
        "2u",
        ":s/o/0/g<CR>",
        "@a",
        "2.",
        "S<Esc>",
        "ci(z<Esc>",
        "dap",
        "3<C-r>",
        "2@a",
        "Vjp",
        "gJ",
    ];
    for seed in 1..=16u64 {
        let (mut buf, mut vim) = setup("one two three\n  four (five) six\nseven eight\n\nnine ten\neleven");
        vim.set_register('a', Register::new("xjA.\u{1b}", RegKind::Char));
        // texts[n] is the text with n undo steps.
        let mut texts = vec![buf.text()];
        let mut rng = seed;
        for _ in 0..80 {
            rng = rng.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let cmd = commands[(rng >> 33) as usize % commands.len()];
            let depth = buf.steps();
            keys(&mut vim, &mut buf, cmd);
            if !matches!(vim.mode(), ModeView::Normal) {
                keys(&mut vim, &mut buf, "<Esc>");
            }
            let now = buf.steps();
            if now > depth && buf.inner.redo_depth() == 0 && !cmd.contains("<C-r>") {
                assert_eq!(now, depth + 1, "seed {seed}: {cmd:?} made more than one step");
                texts.truncate(depth + 1);
                texts.push(buf.text());
            } else if now != depth {
                // `u` / `Ctrl-R`: the text must be the one recorded for that depth.
                assert_eq!(texts.get(now), Some(&buf.text()), "seed {seed}: {cmd:?} to depth {now}");
            } else {
                assert_eq!(texts[now], buf.text(), "seed {seed}: {cmd:?} changed the text without a step");
            }
        }
        // All the way back, one step at a time, then forward again.
        let top = buf.steps() + buf.inner.redo_depth();
        let mut depth = buf.steps();
        while depth > 0 {
            keys(&mut vim, &mut buf, "u");
            depth -= 1;
            assert_eq!(buf.text(), texts[depth], "seed {seed}: undo to depth {depth}");
        }
        assert_eq!(buf.steps(), 0);
        for (want, d) in texts.iter().zip(0..).skip(1).take(top) {
            keys(&mut vim, &mut buf, "<C-r>");
            assert_eq!(&buf.text(), want, "seed {seed}: redo to depth {d}");
        }
    }
}

#[test]
fn the_unnamed_register_is_the_clipboard() {
    let mut buf = TextBuffer::new("one two\nthree");
    let mut vim = Vim::new(Box::new(MemoryClipboard::default()));
    vim.feed_keys(&mut buf, &parse_keys("yiw"));
    assert_eq!(vim.register('"').map(|r| r.text), Some("one".into()));
    // Text copied in another app: charwise, put with p.
    let mut buf = TextBuffer::new("ab");
    let mut vim = Vim::new(Box::new(MemoryClipboard(Some("XY".into()))));
    vim.feed_keys(&mut buf, &parse_keys("p"));
    assert_eq!(buf.text(), "aXYb");
    // Ending in a line break: linewise.
    let mut buf = TextBuffer::new("ab\ncd");
    let mut vim = Vim::new(Box::new(MemoryClipboard(Some("new line\n".into()))));
    vim.feed_keys(&mut buf, &parse_keys("p"));
    assert_eq!(buf.text(), "ab\nnew line\ncd");
}

#[derive(Default)]
struct SharedClip(Rc<RefCell<Option<String>>>);

impl Clipboard for SharedClip {
    fn get(&mut self) -> Option<String> {
        self.0.borrow().clone()
    }
    fn set(&mut self, text: &str) {
        *self.0.borrow_mut() = Some(text.to_owned());
    }
}

#[test]
fn yanks_and_deletes_reach_the_system_clipboard() {
    let clip = Rc::new(RefCell::new(None));
    let mut buf = TextBuffer::new("one two\nthree");
    let mut vim = Vim::new(Box::new(SharedClip(clip.clone())));
    vim.feed_keys(&mut buf, &parse_keys("yy"));
    assert_eq!(clip.borrow().as_deref(), Some("one two\n"));
    vim.feed_keys(&mut buf, &parse_keys("x"));
    assert_eq!(clip.borrow().as_deref(), Some("o"));
    vim.feed_keys(&mut buf, &parse_keys("\"ayw"));
    assert_eq!(clip.borrow().as_deref(), Some("ne "), "a named yank is the unnamed register's too");
    vim.feed_keys(&mut buf, &parse_keys("\"_dd"));
    assert_eq!(clip.borrow().as_deref(), Some("ne "), "the black hole leaves the clipboard alone");
    vim.feed_keys(&mut buf, &parse_keys("\"+yy"));
    assert_eq!(clip.borrow().as_deref(), Some("three\n"));
}

#[test]
fn raven_keys_come_back_as_effects() {
    let (mut buf, mut vim) = setup("text [[link]] here");
    if SHIFT_R_IS_REFINE {
        assert_eq!(keys(&mut vim, &mut buf, "R"), vec![Effect::App(AppKey::Refine)]);
        assert_eq!(buf.text(), "text [[link]] here");
        // Refine on a selection keeps the selection for the page to read.
        assert_eq!(keys(&mut vim, &mut buf, "vlR"), vec![Effect::App(AppKey::Refine)]);
        assert!(vim.visual().is_some());
        keys(&mut vim, &mut buf, "<Esc>");
    }
    for (k, effect) in [
        ("K", AppKey::Peek),
        ("Q", AppKey::Back),
        ("gd", AppKey::FollowLink),
        ("gr", AppKey::Backlinks),
        ("gx", AppKey::OpenUrl),
        ("<C-l>", AppKey::ToggleTask),
        ("<C-^>", AppKey::AlternateNote),
        ("ZZ", AppKey::WriteQuit),
        ("ZQ", AppKey::QuitDiscard),
        ("za", AppKey::Fold('a')),
        ("zM", AppKey::Fold('M')),
    ] {
        assert_eq!(keys(&mut vim, &mut buf, k), vec![Effect::App(effect)], "{k}");
    }
    assert_eq!(keys(&mut vim, &mut buf, ":refine<CR>"), vec![Effect::App(AppKey::Refine)]);
    assert_eq!(buf.text(), "text [[link]] here");
}

#[test]
fn ex_commands_the_engine_does_not_run_go_to_the_host() {
    let (mut buf, mut vim) = setup("abc");
    let effects = keys(&mut vim, &mut buf, ":w<CR>");
    assert!(matches!(&effects[..], [Effect::Ex(c)] if c.name == "w"), "{effects:?}");
    let effects = keys(&mut vim, &mut buf, ":e Some note title<CR>");
    assert!(matches!(&effects[..], [Effect::Ex(c)] if c.name == "e" && c.args == "Some note title"));
    let effects = keys(&mut vim, &mut buf, ":q!<CR>");
    assert!(matches!(&effects[..], [Effect::Ex(c)] if c.name == "q" && c.bang));
    let effects = keys(&mut vim, &mut buf, ":set nu<CR>");
    assert!(matches!(&effects[..], [Effect::Ex(c)] if c.name == "set" && c.args == "nu"));
    assert_eq!(keys(&mut vim, &mut buf, ":noh<CR>"), vec![Effect::Highlight(false)]);
    // History on ↑.
    keys(&mut vim, &mut buf, ":<Up>");
    assert_eq!(vim.cmdline(), Some((':', "noh")));
    keys(&mut vim, &mut buf, "<Up>");
    assert_eq!(vim.cmdline(), Some((':', "set nu")));
    keys(&mut vim, &mut buf, "<Esc>");
    assert_eq!(vim.mode(), ModeView::Normal);
    assert_eq!(buf.text(), "abc");
}

#[test]
fn modes_for_the_status_row() {
    let (mut buf, mut vim) = setup("abc def");
    assert_eq!(vim.mode(), ModeView::Normal);
    keys(&mut vim, &mut buf, "d");
    assert_eq!(vim.mode(), ModeView::OperatorPending);
    assert_eq!(vim.pending_keys(), &[Key::Char('d')]);
    keys(&mut vim, &mut buf, "<Esc>");
    assert_eq!(vim.mode(), ModeView::Normal);
    keys(&mut vim, &mut buf, "\"a2gU");
    assert_eq!(vim.mode(), ModeView::OperatorPending);
    keys(&mut vim, &mut buf, "<Esc>i");
    assert_eq!(vim.mode(), ModeView::Insert);
    keys(&mut vim, &mut buf, "<Esc>gR");
    assert_eq!(vim.mode(), ModeView::Replace);
    keys(&mut vim, &mut buf, "<Esc>v");
    assert_eq!(vim.mode(), ModeView::Visual);
    keys(&mut vim, &mut buf, "V");
    assert_eq!(vim.mode(), ModeView::VisualLine);
    keys(&mut vim, &mut buf, "<C-v>");
    assert_eq!(vim.mode(), ModeView::VisualBlock);
    keys(&mut vim, &mut buf, "<Esc>/");
    assert_eq!(vim.mode(), ModeView::CmdLine('/'));
    keys(&mut vim, &mut buf, "<Esc>qq");
    assert_eq!(vim.recording(), Some('q'));
    keys(&mut vim, &mut buf, "q");
    assert_eq!(vim.recording(), None);
    assert_eq!(buf.text(), "abc def");
}

#[test]
fn marks_follow_lines_inserted_and_deleted_above_them() {
    let (mut buf, mut vim) = setup("a\nb\nc\nd");
    keys(&mut vim, &mut buf, "jjmaggOnew<Esc>");
    assert_eq!(vim.mark('a'), Some(Pos::new(3, 0)));
    keys(&mut vim, &mut buf, "gg2dd");
    assert_eq!(vim.mark('a'), Some(Pos::new(1, 0)));
    keys(&mut vim, &mut buf, "'add");
    assert_eq!(vim.mark('a'), None, "a mark on a deleted line goes");
}

#[test]
fn viewport_keys() {
    let text: String = (0..100).map(|i| format!("line {i}\n")).collect();
    let (mut buf, mut vim) = setup(&text);
    vim.set_viewport(10, 20);
    keys(&mut vim, &mut buf, "H");
    assert_eq!(vim.cursor().line, 10);
    keys(&mut vim, &mut buf, "L");
    assert_eq!(vim.cursor().line, 29);
    keys(&mut vim, &mut buf, "M");
    assert_eq!(vim.cursor().line, 19);
    keys(&mut vim, &mut buf, "3H");
    assert_eq!(vim.cursor().line, 12);
    keys(&mut vim, &mut buf, "<C-d>");
    assert_eq!((vim.cursor().line, vim.top()), (22, 20));
    keys(&mut vim, &mut buf, "<C-u>");
    assert_eq!((vim.cursor().line, vim.top()), (12, 10));
    keys(&mut vim, &mut buf, "zt");
    assert_eq!(vim.top(), 12);
    keys(&mut vim, &mut buf, "zz");
    assert_eq!(vim.top(), 2);
    keys(&mut vim, &mut buf, "zb");
    assert_eq!(vim.top(), 0);
    keys(&mut vim, &mut buf, "50Gzt<C-e><C-e>");
    assert_eq!((vim.top(), vim.cursor().line), (51, 51));
    keys(&mut vim, &mut buf, "<C-y>");
    assert_eq!(vim.top(), 50);
}

#[test]
fn markdown_objects_in_visual_mode_and_with_dot() {
    let (mut buf, mut vim) = setup("a [[one]] b [[two]] c");
    keys(&mut vim, &mut buf, "fovily");
    assert_eq!(vim.register('0').map(|r| r.text), Some("one".into()));
    keys(&mut vim, &mut buf, "cilX<Esc>ftw.");
    assert_eq!(buf.text(), "a [[X]] b [[X]] c");
    let (mut buf, mut vim) = setup("```\nlet a;\nlet b;\n```\nafter");
    keys(&mut vim, &mut buf, "jdic");
    assert_eq!(buf.text(), "```\n```\nafter");
    keys(&mut vim, &mut buf, "u");
    assert_eq!(buf.text(), "```\nlet a;\nlet b;\n```\nafter");
}

#[test]
fn a_failing_command_ends_a_macro() {
    let (mut buf, mut vim) = setup("xa1\nxa2\nb3\nxa4");
    keys(&mut vim, &mut buf, "qa0fax0jq");
    let effects = keys(&mut vim, &mut buf, "10@a");
    assert!(effects.contains(&Effect::Bell));
    // xa2 lost its "a"; b3 has none, so the run stops before xa4.
    assert_eq!(buf.text(), "x1\nx2\nb3\nxa4");
}

#[test]
fn gr_is_replace_mode() {
    let (mut buf, mut vim) = setup("abc");
    keys(&mut vim, &mut buf, "gRxy<Esc>");
    assert_eq!(buf.text(), "xyc");
    if !SHIFT_R_IS_REFINE {
        keys(&mut vim, &mut buf, "0Rz<Esc>");
        assert_eq!(buf.text(), "zyc");
    }
}

/// Keystroke budget (plan §7: ≤ 4 ms p99 at 10 000 lines, vim dispatch included). `check:tui`
/// runs this in a debug build, so the bound is loose; the figures are printed.
#[test]
fn keystrokes_on_a_long_note_stay_fast() {
    let text: String = (0..10_000).map(|i| format!("line {i} with some words (and a pair) here\n")).collect();
    let (mut buf, mut vim) = setup(&text);
    keys(&mut vim, &mut buf, "5000G");
    let seq = parse_keys("jjwwbxdwuiab<Esc>ddpu<C-r>ci(z<Esc>.u>>Vjd/pair<CR>n*#yyp:s/line/LINE/<CR>u");
    let mut times = Vec::new();
    for _ in 0..5 {
        for &k in &seq {
            let t = Instant::now();
            vim.feed(&mut buf, k);
            times.push(t.elapsed().as_micros());
        }
    }
    times.sort_unstable();
    let p99 = times[times.len() * 99 / 100];
    let mean = times.iter().sum::<u128>() / times.len() as u128;
    eprintln!("vim keys on 10 000 lines: mean {mean} µs, p99 {p99} µs, max {} µs", times[times.len() - 1]);
    assert!(p99 < 50_000, "p99 {p99} µs");
}
