//! WAB-178 port: decide whether this launch must stay off the user's screen.
//! Electron auto-detected Playwright's debugging switch; a Tauri run has no
//! such switch, so only `TWOZERO_HEADLESS` decides: `1|true|yes|on` hides the
//! window and the Dock icon, anything else (or unset) shows it.

pub fn resolve(value: Option<&str>) -> bool {
    value.is_some_and(|v| matches!(v.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes" | "on"))
}

#[cfg(test)]
mod tests {
    use super::resolve;

    #[test]
    fn off_unless_asked() {
        assert!(!resolve(None));
        for v in ["0", "false", "no", "off", ""] {
            assert!(!resolve(Some(v)), "{v:?}");
        }
    }

    #[test]
    fn truthy_values_force_headless() {
        for v in ["1", "true", "TRUE", "yes", "on", " 1 "] {
            assert!(resolve(Some(v)), "{v:?}");
        }
    }
}
