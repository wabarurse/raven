//! Unit tests of the engine beyond the golden: undo grouping, the clipboard, effects.

use super::*;

fn setup(text: &str) -> (TextBuffer, Vim) {
    (TextBuffer::new(text), Vim::default())
}

fn keys(vim: &mut Vim, buf: &mut TextBuffer, k: &str) -> Vec<Effect> {
    vim.feed_keys(buf, &parse_keys(k))
}

#[test]
fn smoke() {
    let (mut buf, mut vim) = setup("hello world");
    keys(&mut vim, &mut buf, "dw");
    assert_eq!(buf.text(), "world");
}
