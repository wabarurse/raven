//! The clipboard over OSC 52 (an SSH session; every pty run is in this mode) with the vim
//! editor (v2 §1.3: the unnamed register is the clipboard). A terminal never hands its
//! clipboard back: a yank goes out as OSC 52 and `p` puts back what this run yanked; before
//! anything was yanked `p` says so; the terminal's own paste arrives bracketed, as before.

use base64::Engine as _;
use raven_testkit::TempData;

use crate::Keys as _;
use crate::{keys, start_and_write};

#[test]
fn a_yank_goes_out_as_osc_52_and_p_puts_it_back() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "copy me", &[]);
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");

    // Nothing yanked yet: vim's message, and the note is unchanged.
    session.send("p");
    session.wait_for_text("E353: Nothing in register");

    // `yiw` yanks a word: out as OSC 52 to the terminal…
    session.send("0yiw");
    let escape = format!("\x1b]52;c;{}\x07", base64::engine::general_purpose::STANDARD.encode("copy"));
    session.wait_for("the yank to go out as OSC 52", |_| {
        session.raw().windows(escape.len()).any(|window| window == escape.as_bytes())
    });
    // …and `$p` puts it back after the last char.
    session.send("$p");
    session.wait_for_text("copy mecopy");

    // The terminal's own paste still arrives as a bracketed paste (after the cursor).
    session.send(&keys::paste(" pasted"));
    session.wait_for_text("copy mecopy pasted");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
