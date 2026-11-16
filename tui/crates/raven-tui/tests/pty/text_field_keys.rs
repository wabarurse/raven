//! macOS text-field keys in the editor, on the real binary, with the exact bytes terminals send
//! (owner 2026-11-16: "option delete doesnt work in the note editor", "opt arrow keys also dont
//! work"). Captured from Ghostty 1.4 with the owner's config (kitty keyboard protocol on, as raven
//! asks Ghostty for it): Option+Delete `CSI 127;3u`, Option+← / → `ESC b` / `ESC f`, Cmd+Delete
//! `^U`, Esc `CSI 27u`; without the protocol Option+Delete is `ESC DEL`. kitty and WezTerm send
//! Option+← / → as `CSI 1;3D` / `CSI 1;3C`, Ctrl+← / → as `CSI 1;5D` / `CSI 1;5C`, and kitty
//! Cmd+Delete as `CSI 127;9u`; iTerm2's "Natural Text Editing" sends `^W` for Option+Delete.

use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{Keys, keys, start_and_write};

/// The note's first text row (under the page header and the title row), trimmed.
fn first_row(screen: &str) -> String {
    screen.lines().nth(5).unwrap_or("").trim().to_owned()
}

fn wait_row(session: &Session, want: &str) {
    session.wait_for(&format!("the note to read {want:?}"), |screen| first_row(screen) == want);
}

fn nap() {
    std::thread::sleep(std::time::Duration::from_millis(80));
}

/// One terminal's bytes for the keys.
struct Terminal {
    name: &'static str,
    option_delete: &'static str,
    option_left: &'static str,
    option_right: &'static str,
    cmd_delete: &'static str,
}

const TERMINALS: &[Terminal] = &[
    // Captured: Ghostty 1.4, the owner's config, kitty keyboard protocol on.
    Terminal {
        name: "ghostty",
        option_delete: "\x1b[127;3u",
        option_left: "\x1bb",
        option_right: "\x1bf",
        cmd_delete: "\x15",
    },
    // Captured: Ghostty 1.4 without the protocol; Apple Terminal with "Use Option as Meta key"
    // (Option+← / → are `ESC b` / `ESC f` there by default).
    Terminal {
        name: "legacy",
        option_delete: "\x1b\x7f",
        option_left: "\x1bb",
        option_right: "\x1bf",
        cmd_delete: "\x15",
    },
    // kitty with the protocol on (Option is Alt, Cmd is Super).
    Terminal {
        name: "kitty",
        option_delete: "\x1b[127;3u",
        option_left: "\x1b[1;3D",
        option_right: "\x1b[1;3C",
        cmd_delete: "\x1b[127;9u",
    },
    // WezTerm: Option+Delete `ESC DEL`; Ctrl+← / → for words as on Linux.
    Terminal {
        name: "wezterm",
        option_delete: "\x1b\x7f",
        option_left: "\x1b[1;5D",
        option_right: "\x1b[1;5C",
        cmd_delete: "\x15",
    },
    // iTerm2 with the "Natural Text Editing" key preset.
    Terminal {
        name: "iterm2",
        option_delete: "\x17",
        option_left: "\x1bb",
        option_right: "\x1bf",
        cmd_delete: "\x15",
    },
];

#[cfg(unix)]
#[test]
fn option_delete_option_arrows_and_cmd_delete_edit_by_word_in_every_terminal() {
    for terminal in TERMINALS {
        let data = TempData::new();
        let mut session = start_and_write(&data, "alpha beta gamma", &[]);
        let name = terminal.name;
        // Insert mode, at the end. Option+Delete: the word before the cursor goes.
        session.send(terminal.option_delete);
        wait_row(&session, "alpha beta");
        assert!(session.screen().contains("INSERT"), "{name}: still typing\n{}", session.screen());
        // Option+←: to the start of `beta`; typing goes in there.
        session.send(terminal.option_left);
        nap();
        session.send("X");
        wait_row(&session, "alpha Xbeta");
        // Option+← twice: to the start of the line; Option+→: past `alpha`.
        session.send(terminal.option_left);
        nap();
        session.send(terminal.option_left);
        nap();
        session.send(terminal.option_right);
        nap();
        session.send("!");
        wait_row(&session, "alpha! Xbeta");
        // Cmd+Delete: everything before the cursor on the line. `^U` is vim's Ctrl-U: what was
        // typed since the cursor moved (`!`), then the rest on a second press; kitty's
        // `CSI 127;9u` takes it all at once and the second press finds nothing left.
        session.send(terminal.cmd_delete);
        nap();
        session.send(terminal.cmd_delete);
        nap();
        session.send("<");
        let screen =
            session.wait_for(&format!("{name}: cmd+delete"), |screen| first_row(screen).starts_with('<'));
        assert_eq!(first_row(&screen), "< Xbeta", "{name}\n{screen}");
        assert!(screen.contains("INSERT"), "{name}: Insert mode all along\n{screen}");

        // Normal mode: Option+← / → are `b` / `w`.
        nap();
        session.send(keys::ESC);
        session.wait_for_text("NORMAL");
        session.send("0");
        nap();
        session.send(terminal.option_right);
        nap();
        session.send("ix");
        wait_row(&session, "< xXbeta");
        nap();
        session.send(keys::ESC);
        session.wait_for_text("NORMAL");
        session.send(terminal.option_left);
        nap();
        session.send("iy");
        wait_row(&session, "y< xXbeta");
        nap();
        session.send(keys::ESC);
        session.wait_for_text("NORMAL");

        // The `:` line: type, Option+Delete, Option+← and type in the middle, Enter runs it.
        session.send(":set so=7 extra");
        session.wait_for_text(":set so=7 extra");
        session.send(terminal.option_delete);
        session.wait_for(&format!("{name}: the : line"), |screen| {
            screen.contains(":set so=7") && !screen.contains("extra")
        });
        session.send(terminal.option_left);
        nap();
        session.send("2");
        session.wait_for_text(":set so=27");
        // Three words back (`27`, `so`, `set`), one forward: after `set`.
        for _ in 0..3 {
            session.send(terminal.option_left);
            nap();
        }
        session.send(terminal.option_right);
        nap();
        session.send(" nu");
        session.wait_for_text(":set nu so=27");
        session.send("\r");
        // Cmd+Delete on the `:` line: all before the cursor.
        session.send(":garbage here");
        session.wait_for_text(":garbage here");
        session.send(terminal.cmd_delete);
        nap();
        session.send(terminal.cmd_delete);
        nap();
        session.send("set so?\r");
        session.wait_for_text("scrolloff=27");
        session.quit();
        assert_eq!(session.wait_exit(), 0, "{name}");
    }
}

/// A person's `Esc` then `Backspace` (each in a read of its own) is Esc — Insert mode ends —
/// then Backspace in Normal mode (one left), never Option+Delete; with the kitty protocol Esc
/// is `CSI 27u` and cannot be mistaken at all.
#[cfg(unix)]
#[test]
fn esc_then_backspace_typed_quickly_leaves_insert_mode_and_deletes_nothing() {
    for esc in ["\x1b", "\x1b[27u"] {
        let data = TempData::new();
        let mut session = start_and_write(&data, "one two three", &[]);
        nap();
        session.send(esc);
        nap();
        session.send("\x7f");
        session.wait_for_text("NORMAL");
        nap();
        // Esc put the cursor on the last char, Backspace one further left: `x` takes the
        // second `e` of `three` and nothing else changed.
        session.send("x");
        wait_row(&session, "one two thre");
        let mut session: Session = session;
        session.quit();
        assert_eq!(session.wait_exit(), 0);
    }
}
