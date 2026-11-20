# raven-tui (Rust + ratatui) — archived

Archived 2026-11-19. Replaced by the Bun + TypeScript + OpenTUI app in [`tui/`](../../tui), which is
what `make tui`, `make install-tui` and `npm run check:tui` build and test.

This folder is the Rust terminal app as it was at its last commit (branch `tui-v2-owner-feedback-2`,
v2 V1–V8 plus the owner-feedback rounds). It is kept for reference — its byte-level behaviour was
the oracle the TypeScript port was checked against — and is **not built or tested by default**:
no root npm script, no Makefile target, no CI job and no other crate or package refers to it.

Build it by hand (Rust stable, macOS or Linux):

```sh
cd archive/raven-tui-rust
cargo build --release -p raven-tui      # → target/release/raven-tui
```

`write_fixture.rs` is the example that wrote `tui/test/fixtures/rust-data-dir` (copy it to
`crates/raven-tui/examples/` to run it: `cargo run --example write_fixture -- <dir>`). Its tests
(`cargo test`) were written for the layout under `tui/`; some of them read files by paths relative to
that old location (golden files, the desktop sources, the old `tui/scripts`) and are not maintained.
