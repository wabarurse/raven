//! What runs before the app or a `raven-tui settings …` command: the move from the v1 folder
//! (v2 plan §4, D3), then the `settings` subcommands. These print to the shell; none takes over
//! the terminal.

use std::io::Read as _;

use raven_net::{HttpClient, Policy};
use raven_store::migrate::{self, Outcome, Step};
use raven_store::settings::{self, SettingsFile};
use raven_store::{DataDir, RunEnv, Secret};

use crate::cli::SettingsAction;
use crate::settings::SettingsEnv;

/// `RAVEN_TUI_MIGRATION_KILL_AT=<step>`: the process kills itself (SIGKILL) at that step of the
/// move, so the pty suite can check a real kill. Honoured only when `RAVEN_TUI_LEGACY_DIR`
/// names the v1 folder, i.e. only in tests.
pub const KILL_AT_ENV: &str = "RAVEN_TUI_MIGRATION_KILL_AT";

/// Resolves the data dir and moves the v1 folder into it when it should. Returns the dir and
/// the line to show once the app is up (printed to stderr too).
pub fn prepare(
    env: &RunEnv,
    var: &dyn Fn(&str) -> Option<String>,
) -> anyhow::Result<(DataDir, Option<String>)> {
    let data = DataDir::resolve(env)?;
    let kill_at = env.legacy_dir.as_ref().and_then(|_| var(KILL_AT_ENV)).and_then(|name| Step::named(&name));
    let mut hook = |step: Step| -> std::io::Result<()> {
        if Some(step) == kill_at {
            let _ =
                std::process::Command::new("kill").arg("-KILL").arg(std::process::id().to_string()).status();
            std::thread::sleep(std::time::Duration::from_secs(10));
        }
        Ok(())
    };
    let line = match migrate::migrate_if_needed(env, data.base(), &mut hook)? {
        Outcome::NotNeeded => None,
        Outcome::Migrated(report) => {
            let mut lines = vec![report.line()];
            lines.extend(report.notes.iter().cloned());
            Some(lines.join(" · "))
        }
        Outcome::Finished(kept_as) => {
            Some(format!("finished moving raven-tui's data; the old folder is kept as {}", kept_as.display()))
        }
    };
    if let Some(line) = &line {
        eprintln!("{}: {line}", raven_core::ident::APP_NAME);
    }
    Ok((data, line))
}

fn settings_env(var: &dyn Fn(&str) -> Option<String>, dev: bool) -> SettingsEnv {
    SettingsEnv {
        test_api_url: var("RAVEN_TEST_API_URL"),
        env_api_url: var("RAVEN_API_URL"),
        env_token: var("RAVEN_API_TOKEN").map(Secret::new).filter(|token| !token.is_empty()),
        dev,
        env_openai_key: var(raven_net::refine::KEY_ENV).map(Secret::new).filter(|key| !key.is_empty()),
    }
}

/// `raven-tui settings [path|set|check]`. Returns the exit code.
pub fn run(
    data: &DataDir,
    action: Option<SettingsAction>,
    var: &dyn Fn(&str) -> Option<String>,
) -> anyhow::Result<u8> {
    data.create()?;
    let path = data.settings_path();
    settings::create_if_missing(&path)?;
    match action {
        Some(SettingsAction::Path) => {
            println!("{}", path.display());
            Ok(0)
        }
        Some(SettingsAction::Set { key, value }) => {
            let value = if value == "-" {
                let mut read = String::new();
                std::io::stdin().read_to_string(&mut read)?;
                read
            } else {
                value
            };
            match settings::set(&path, &key, value.trim()) {
                Ok(()) => {
                    let shown = if settings::is_secret(&key) {
                        "(hidden)".to_owned()
                    } else {
                        value.trim().to_owned()
                    };
                    println!("{key} = {shown} · {}", path.display());
                    Ok(0)
                }
                Err(error) => {
                    eprintln!("{}: {error}", raven_core::ident::APP_NAME);
                    Ok(1)
                }
            }
        }
        Some(SettingsAction::Check) => check(data, var),
        None => {
            let editor = crate::settings::editor_command(var);
            let status = crate::settings::run_editor(&editor, &path)?;
            let (_, loaded) = SettingsFile::open(&path)?;
            for notice in &loaded.notices {
                eprintln!("{notice}");
            }
            Ok(u8::from(!status.success() || loaded.problem.is_some()))
        }
    }
}

/// `settings check`: one line each — the file, the server's /health and an authenticated sync
/// request, the OpenAI key (`GET /v1/models/{model}`, which costs nothing).
fn check(data: &DataDir, var: &dyn Fn(&str) -> Option<String>) -> anyhow::Result<u8> {
    let path = data.settings_path();
    let (file, loaded) = SettingsFile::open(&path)?;
    let mut failed = false;
    match &loaded.problem {
        Some(problem) => {
            println!("FAIL  settings  {problem}");
            failed = true;
        }
        None => println!("ok    settings  {}", path.display()),
    }
    for notice in loaded.notices.iter().filter(|_| loaded.problem.is_none()) {
        println!("      settings  {notice}");
    }
    let env = settings_env(var, data.is_dev());
    let effective = env.effective(file.current());
    let test_openai_url = var(raven_net::refine::TEST_URL_ENV);
    let pinned = env.test_api_url.is_some() || test_openai_url.is_some();
    let policy = if pinned { Policy::LoopbackOnly } else { Policy::from_env() };
    let http = HttpClient::new(policy.for_dev(data.is_dev()))?;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    let (answer, error) =
        runtime.block_on(crate::sync_worker::test_connection(&http, &effective.server, &effective.token));
    let token_from = if effective.token_from_env { " (token from RAVEN_API_TOKEN)" } else { "" };
    println!(
        "{}  server    {} · {answer}{token_from}",
        if error { "FAIL" } else { "ok  " },
        effective.server
    );
    failed |= error;
    let refine = &effective.refine;
    if refine.key.is_empty() {
        // Not a failure: everything but refine works without it.
        println!("      openai    no openai_api_key yet · refine needs one ({})", raven_net::refine::NO_KEY);
    } else {
        let openai = raven_net::refine::OpenAi::new(
            http.clone(),
            &raven_net::refine::api_base(test_openai_url.as_deref()),
        );
        let checked = runtime.block_on(openai.check_key(&refine.key, &refine.model));
        let key_from = if effective.refine_key_from_env { " (key from OPENAI_API_KEY)" } else { "" };
        match checked {
            Ok(()) => println!("ok    openai    {} · the key works{key_from}", refine.model),
            Err(message) => {
                println!("FAIL  openai    {} · {message}{key_from}", refine.model);
                failed = true;
            }
        }
    }
    Ok(u8::from(failed))
}
