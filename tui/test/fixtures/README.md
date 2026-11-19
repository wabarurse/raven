# Test fixtures

`rust-data-dir/` is a raven data dir written by the Rust raven-tui (branch
`tui-v2-owner-feedback-2`, head bfa836f8) with `write_fixture.rs`, built as an example of the
Rust `raven-tui` crate: `cargo run --example write_fixture -- <dir>`. Its stdout is
`rust-data-dir.ids.json`. `test/store/rust-data-dir.test.ts` opens a copy of it with the
TypeScript app's store and checks every file reads, then writes it back.
