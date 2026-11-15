//! P11: Ctrl-V with the clipboard over OSC 52 (an SSH session; every pty run is in this mode).
//! A terminal never hands its clipboard back, so P1 left Ctrl-V doing nothing there. Now the
//! text this run copied last comes back, and before any copy the status bar says to use the
//! terminal's own paste key (whose paste arrives bracketed, as before).

use base64::Engine as _;
use raven_testkit::TempData;

use crate::Keys as _;
use crate::{keys, start_and_write};

const CTRL_C: &str = "\x03";
const CTRL_V: &str = "\x16";

#[test]
fn ctrl_v_over_osc_52_pastes_what_this_run_copied() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "copy me", &[]);

    // Nothing copied yet: a hint, and the note is unchanged.
    session.send(CTRL_V);
    session.wait_for_text("nothing copied here yet");
    assert!(!session.screen().contains("copy mecopy me"));

    // Ctrl-A selects the note, Ctrl-C copies it: out as OSC 52 to the terminal…
    session.send(keys::CTRL_A);
    session.send(CTRL_C);
    let escape = format!("\x1b]52;c;{}\x07", base64::engine::general_purpose::STANDARD.encode("copy me"));
    session.wait_for("the copy to go out as OSC 52", |_| {
        session.raw().windows(escape.len()).any(|window| window == escape.as_bytes())
    });
    // …and Ctrl-V at the end of the note pastes it back.
    session.send(keys::CTRL_END);
    session.send(CTRL_V);
    session.wait_for_text("copy mecopy me");

    // The terminal's own paste still arrives as a bracketed paste.
    session.send(&keys::paste(" pasted"));
    session.wait_for_text("copy mecopy me pasted");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
