//! The app's side of `~/.raven/settings.toml` (v2 plan §4): which server, token and picture mode
//! a run uses once the environment has had its say, and what changes when the file is saved
//! again — from `:settings` (V3's command row; F2 and the ribbon's settings button until then)
//! or from another shell.
//!
//! The environment wins for its run and is never written (`RAVEN_TEST_API_URL`,
//! `RAVEN_API_URL`, `RAVEN_API_TOKEN`, `OPENAI_API_KEY`); then the file; then the defaults
//! (`raven_net::server`, `[refine]` of `settings::TEMPLATE`).

use raven_net::resolve_api_url;
use raven_store::settings::{Settings, SettingsFile};
use raven_store::{Secret, StoreError};

use crate::app::App;
use crate::attach::probe::ImagesMode;
use crate::event::{Command, SyncRequest};
use crate::refine_worker::Config as RefineConfig;
use crate::remote_worker::RemoteRequest;

/// What the environment says before the file is read.
#[derive(Clone, Debug, Default)]
pub struct SettingsEnv {
    /// `RAVEN_TEST_API_URL`: pins the run to a loopback server.
    pub test_api_url: Option<String>,
    /// `RAVEN_API_URL`.
    pub env_api_url: Option<String>,
    /// `RAVEN_API_TOKEN`.
    pub env_token: Option<Secret>,
    /// `IS_DEV=true`.
    pub dev: bool,
    /// `OPENAI_API_KEY`: ✦ refine's key for this run.
    pub env_openai_key: Option<Secret>,
}

/// The values a run uses, the environment applied.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Effective {
    pub server: String,
    /// The server without `server_url`: what an empty one means.
    pub default_server: String,
    pub token: Secret,
    pub token_from_env: bool,
    /// `[display] images`, when it names a mode (`auto` leaves the choice to the probe).
    pub images: Option<ImagesMode>,
    /// ✦ refine: `openai_api_key` (or `OPENAI_API_KEY`) and `[refine] model` / `effort`.
    pub refine: RefineConfig,
    pub refine_key_from_env: bool,
    /// `[display] line_numbers`: `off`, `absolute` or `relative` (the editor's `:set nu` / `rnu`).
    pub line_numbers: String,
    /// `[display] icons`: Nerd Font symbols or ASCII (`raven_core::icons`).
    pub icons: raven_core::icons::Set,
}

/// `[display] images` as the attachments module names its modes.
pub fn images_mode(name: &str) -> Option<ImagesMode> {
    match name {
        "auto" => None,
        "blocks" => ImagesMode::named("halfblocks"),
        other => ImagesMode::named(other),
    }
}

impl SettingsEnv {
    pub fn effective(&self, settings: &Settings) -> Effective {
        let resolve = |saved: Option<&str>| {
            resolve_api_url(self.test_api_url.as_deref(), saved, self.env_api_url.as_deref(), self.dev)
        };
        let (token, token_from_env) = match &self.env_token {
            Some(token) if !token.is_empty() => (token.clone(), true),
            _ => (settings.api_token.clone(), false),
        };
        let (key, refine_key_from_env) = match &self.env_openai_key {
            Some(key) if !key.is_empty() => (key.clone(), true),
            _ => (settings.openai_api_key.clone(), false),
        };
        let model = settings.refine.model.trim();
        Effective {
            server: resolve(Some(settings.server_url.as_str())),
            default_server: resolve(None),
            token,
            token_from_env,
            images: images_mode(&settings.display.images),
            refine: RefineConfig {
                key,
                model: if model.is_empty() { raven_net::refine::MODEL_ID } else { model }.to_owned(),
                effort: settings.refine.effort.clone(),
            },
            refine_key_from_env,
            line_numbers: settings.display.line_numbers.clone(),
            icons: raven_core::icons::Set::named(&settings.display.icons).unwrap_or_default(),
        }
    }
}

/// The line the status row shows for what a read of the file found, if anything.
pub fn notice(notices: &[String]) -> Option<String> {
    (!notices.is_empty()).then(|| notices.join(" · "))
}

/// Reads the file again and applies what changed: a new server or token restarts sync with it
/// (unless the environment pins that value), a new picture mode is used from the next frame.
/// A file that does not parse changes nothing and says where it broke.
pub fn reload(app: &mut App, file: &mut SettingsFile, env: &SettingsEnv) -> Vec<Command> {
    let loaded = match file.reload() {
        Ok(loaded) => loaded,
        Err(error) => {
            app.notice = Some(read_failed(&error));
            return Vec::new();
        }
    };
    app.notice = notice(&loaded.notices);
    let effective = env.effective(file.current());
    let mut commands = Vec::new();
    if effective.server != app.sync.server && !app.sync.pinned {
        app.sync.default_server.clone_from(&effective.default_server);
        commands.extend(app.sync.set_server(&effective.server));
    }
    if effective.token != app.sync.token && !app.sync.token_from_env {
        app.sync.token = effective.token.clone();
        commands.push(Command::Remote(RemoteRequest::SetToken(effective.token.clone())));
        commands.push(Command::Sync(SyncRequest::SetToken(effective.token)));
        // A sync that failed with "api token rejected" recovers on this run.
        commands.extend(app.sync.sync_again());
    }
    if let Some(mode) = effective.images
        && mode != app.attach.mode
    {
        crate::attach::set_images(app, mode);
    }
    commands.extend(crate::refine::configure(app, effective.refine));
    // `[graph]`: a change is laid out now if the graph is on screen.
    crate::graph::configure(app, &file.current().graph);
    crate::graph::after_update(app, &mut commands);
    crate::attach::apply_display(app, &file.current().display);
    crate::vim_editor::set_line_numbers(app, &effective.line_numbers);
    set_icons(app, effective.icons);
    app.request_draw();
    commands
}

/// `[display] icons`: what this (the UI) thread draws icons with from the next frame. A note's
/// layout holds the glyphs it was laid out with, so the open one is laid out again.
pub fn set_icons(app: &mut App, set: raven_core::icons::Set) {
    if raven_core::icons::current() == set {
        return;
    }
    raven_core::icons::set(set);
    if let Some(open) = app.note.as_mut() {
        open.editor.embeds_changed();
    }
}

pub fn read_failed(error: &StoreError) -> String {
    format!("settings.toml was not read: {error}")
}

/// The editor `:settings` and `raven-tui settings` open the file with: `$VISUAL`, else
/// `$EDITOR`, else `vi`. Split on whitespace, so `EDITOR="code --wait"` works.
pub fn editor_command(var: impl Fn(&str) -> Option<String>) -> Vec<String> {
    let chosen = var("VISUAL").or_else(|| var("EDITOR")).filter(|value| !value.trim().is_empty());
    let words: Vec<String> =
        chosen.unwrap_or_else(|| "vi".to_owned()).split_whitespace().map(str::to_owned).collect();
    if words.is_empty() { vec!["vi".to_owned()] } else { words }
}

/// Runs the editor on `path` and waits for it. The terminal must already be the shell's.
pub fn run_editor(command: &[String], path: &std::path::Path) -> std::io::Result<std::process::ExitStatus> {
    let (program, args) = command.split_first().expect("editor_command never returns an empty command");
    std::process::Command::new(program).args(args).arg(path).status()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_editor_is_visual_then_editor_then_vi() {
        let vars = |pairs: &'static [(&'static str, &'static str)]| {
            move |name: &str| pairs.iter().find(|(key, _)| *key == name).map(|(_, value)| (*value).to_owned())
        };
        assert_eq!(editor_command(vars(&[])), ["vi"]);
        assert_eq!(editor_command(vars(&[("EDITOR", "nano")])), ["nano"]);
        assert_eq!(
            editor_command(vars(&[("EDITOR", "nano"), ("VISUAL", "code --wait")])),
            ["code", "--wait"]
        );
        assert_eq!(editor_command(vars(&[("VISUAL", "  ")])), ["vi"]);
    }

    #[test]
    fn the_environment_wins_for_its_run() {
        let mut settings = Settings {
            server_url: "http://127.0.0.1:9001".to_owned(),
            api_token: Secret::new("from-file"),
            ..Settings::default()
        };
        let plain = SettingsEnv::default();
        let found = plain.effective(&settings);
        assert_eq!(
            (found.server.as_str(), found.token.expose(), found.token_from_env),
            ("http://127.0.0.1:9001", "from-file", false)
        );
        let env = SettingsEnv {
            env_api_url: Some("http://127.0.0.1:9002".to_owned()),
            env_token: Some(Secret::new("from-env")),
            ..SettingsEnv::default()
        };
        let found = env.effective(&settings);
        assert_eq!(
            (found.server.as_str(), found.token.expose(), found.token_from_env),
            ("http://127.0.0.1:9002", "from-env", true)
        );
        // A dev run never takes the production server from the file.
        settings.server_url = raven_net::PROD_API_URL.to_owned();
        let dev = SettingsEnv { dev: true, ..SettingsEnv::default() };
        assert_eq!(dev.effective(&settings).server, raven_net::LOCAL_API_URL);
        // ✦ refine: the file's key, model and effort, the key from OPENAI_API_KEY first.
        settings.openai_api_key = Secret::new("sk-file");
        settings.refine.effort = "medium".to_owned();
        let found = plain.effective(&settings);
        assert_eq!(
            (found.refine.key.expose(), found.refine.model.as_str(), found.refine.effort.as_str()),
            ("sk-file", "gpt-6-luna", "medium")
        );
        assert!(!found.refine_key_from_env);
        let keyed = SettingsEnv { env_openai_key: Some(Secret::new("sk-env")), ..SettingsEnv::default() };
        let found = keyed.effective(&settings);
        assert_eq!((found.refine.key.expose(), found.refine_key_from_env), ("sk-env", true));
        settings.refine.model = "  ".to_owned();
        assert_eq!(plain.effective(&settings).refine.model, "gpt-6-luna", "an empty model is the default");
        assert_eq!(images_mode("blocks").map(ImagesMode::name), Some("halfblocks"));
        assert_eq!(images_mode("auto"), None);
    }
}
