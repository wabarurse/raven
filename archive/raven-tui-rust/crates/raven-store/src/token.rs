//! Secrets. The server's API token and the OpenAI key live in `settings.toml` (v2 plan §4,
//! `settings.rs`); what stays here is the [`Secret`] they are carried in. A value from the
//! environment (`RAVEN_API_TOKEN`, `OPENAI_API_KEY`) wins for its run and is never written;
//! that resolution is the app's (`raven-tui/src/settings.rs`).
//!
//! A token is carried as a [`Secret`]: its `Debug` output is redacted, so it cannot reach a
//! log, a panic message or a test failure by accident.

/// A token. Compares and clones like a string; prints as `Secret(…)`.
#[derive(Clone, Default, PartialEq, Eq)]
pub struct Secret(String);

impl Secret {
    /// Trims, like `saveApiToken` in `shared/ui/src/lib/config.ts`.
    pub fn new(value: impl AsRef<str>) -> Self {
        Self(value.as_ref().trim().to_owned())
    }

    /// The token itself. Only the HTTP client may call this.
    pub fn expose(&self) -> &str {
        &self.0
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// What a screen shows instead: one bullet per character, like a password field.
    pub fn masked(&self) -> String {
        "•".repeat(self.0.chars().count())
    }
}

impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(if self.0.is_empty() { "Secret(empty)" } else { "Secret(…)" })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_secret_never_prints_itself() {
        let secret = Secret::new("hunter2-hunter2");
        assert_eq!(format!("{secret:?}"), "Secret(…)");
        assert_eq!(Secret::new("  trimmed \n").expose(), "trimmed");
        assert_eq!(secret.masked(), "•••••••••••••••");
        assert_eq!(format!("{:?}", Secret::default()), "Secret(empty)");
    }
}
