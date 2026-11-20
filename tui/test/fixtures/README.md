# Test fixtures

`rust-data-dir/` is a raven data dir written by the Rust raven-tui (branch
`tui-v2-owner-feedback-2`, head bfa836f8; its `write_fixture.rs` example is archived with the Rust
app at `archive/raven-tui-rust/write_fixture.rs`). Its stdout is
`rust-data-dir.ids.json`. `test/store/rust-data-dir.test.ts` opens a copy of it with the
TypeScript app's store and checks every file reads, then writes it back.
