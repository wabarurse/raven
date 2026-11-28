# Test fixtures

`rust-data-dir/` is a raven data dir written by the Rust raven-tui (branch
`tui-v2-owner-feedback-2`, head bfa836f8; its `write_fixture.rs` example is archived with the Rust
app, which was deleted on 2026-11-28 — `git show 0776b08:archive/raven-tui-rust/write_fixture.rs`). Its stdout is
`rust-data-dir.ids.json`. `test/store/rust-data-dir.test.ts` opens a copy of it with the
TypeScript app's store and checks every file reads, then writes it back.

`attachment.png` (1200×800) and `attachment.pdf` came from the desktop app's e2e fixtures, and
`video.mp4` (a generated, silent two-second H.264 clip, 320×180, 24 fps; synthetic gradient, no
third-party content) from the repo's shared `tests/fixtures`; moved here on 2026-11-28 when the
desktop and Capacitor apps were deleted. The attachment flows import, show and play them.
