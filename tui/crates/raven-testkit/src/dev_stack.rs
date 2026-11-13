//! The throwaway dev stack of `npm run test:tui:sync` (`tui/scripts/sync-roundtrip.mjs`): the
//! real Go API on a loopback port over `docker-compose.dev.yml`, and a second device running
//! the TypeScript sync engine the desktop and mobile apps run (`tui/scripts/second-client.ts`).
//!
//! The runner passes where they are through the environment. A test that needs them is
//! `#[ignore]`d, so `cargo test` never looks for a server; run alone it fails here, saying how
//! it is meant to be run.

use std::path::PathBuf;
use std::process::Command;

use serde_json::Value;

const HOW: &str = "this test needs the dev stack: run `npm run test:tui:sync`";

/// Where the runner put the API, its token and the second device's program.
pub struct DevStack {
    url: String,
    token: String,
    node: PathBuf,
    client: PathBuf,
}

fn var(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set — {HOW}"))
}

/// `http://127.0.0.1:<port>` and its spellings; nothing else is ever a dev stack.
fn is_on_this_machine(url: &str) -> bool {
    ["http://127.0.0.1:", "http://localhost:", "http://[::1]:"].iter().any(|prefix| {
        url.strip_prefix(prefix)
            .is_some_and(|port| !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()))
    })
}

impl DevStack {
    pub fn from_env() -> Self {
        let url = var("RAVEN_TEST_API_URL").trim_end_matches('/').to_owned();
        assert!(is_on_this_machine(&url), "{url} is not on this machine — {HOW}");
        Self {
            url,
            token: var("SYNC_TEST_API_TOKEN"),
            node: PathBuf::from(var("RAVEN_TUI_NODE")),
            client: PathBuf::from(var("RAVEN_TUI_SECOND_CLIENT")),
        }
    }

    pub fn url(&self) -> &str {
        &self.url
    }

    /// The token the API was started with. It rejects every `/api` call without it.
    pub fn token(&self) -> &str {
        &self.token
    }

    /// A new device with nothing on it.
    pub fn second_device(&self) -> SecondDevice<'_> {
        let dir = tempfile::Builder::new()
            .prefix("raven-tui-second-client-")
            .tempdir()
            .expect("a temp dir can be created");
        SecondDevice { stack: self, dir }
    }
}

/// The TypeScript engine on its own database and blob dir. Each [`SecondDevice::run`] is one
/// start of the program; what it queued stays queued for the next.
pub struct SecondDevice<'a> {
    stack: &'a DevStack,
    dir: tempfile::TempDir,
}

impl SecondDevice<'_> {
    /// Runs the steps in order and returns what the device holds afterwards:
    /// `{created, notes, trash, files, pending}`.
    pub fn run(&self, steps: Value) -> Value {
        // A cleared environment: the program is told this server and nothing else.
        let output = Command::new(&self.stack.node)
            .env_clear()
            .env("PATH", std::env::var_os("PATH").unwrap_or_default())
            .env("NODE_NO_WARNINGS", "1")
            .env("SYNC_TEST_API_URL", &self.stack.url)
            .env("SYNC_TEST_API_TOKEN", &self.stack.token)
            .arg(&self.stack.client)
            .arg(self.dir.path())
            .arg(steps.to_string())
            .output()
            .expect("node starts");
        let stdout = String::from_utf8_lossy(&output.stdout);
        assert!(
            output.status.success(),
            "the second device failed on {steps}:\n{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let line = stdout.lines().last().unwrap_or_default();
        serde_json::from_str(line)
            .unwrap_or_else(|error| panic!("the second device printed {stdout:?}: {error}"))
    }

    /// `run([{op:"sync"}])`.
    pub fn sync(&self) -> Value {
        self.run(serde_json::json!([{ "op": "sync" }]))
    }
}

/// The entry of a `notes` / `trash` / `files` list with this id.
pub fn by_id<'a>(list: &'a Value, id: &str) -> Option<&'a Value> {
    list.as_array()?.iter().find(|entry| entry["id"] == id)
}

#[cfg(test)]
mod tests {
    use super::is_on_this_machine;

    #[test]
    fn only_a_loopback_origin_is_a_dev_stack() {
        for url in ["http://127.0.0.1:8080", "http://localhost:1", "http://[::1]:49152"] {
            assert!(is_on_this_machine(url), "{url}");
        }
        for url in [
            "https://127.0.0.1:8080",
            "http://127.0.0.1.example.com:80",
            "http://127.0.0.1:80@example.com",
            "http://localhost:80/x",
            "http://localhost:",
            "http://10.0.0.171:8080",
            "https://example.com",
        ] {
            assert!(!is_on_this_machine(url), "{url}");
        }
    }
}
