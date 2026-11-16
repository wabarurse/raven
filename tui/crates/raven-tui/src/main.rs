//! raven-tui — the binary. Everything lives in the library; this parses the command line, moves
//! the v1 folder into `~/.raven` when it should, and picks between the app, the self-test and
//! `raven-tui settings …`.

use std::io::IsTerminal;
use std::process::ExitCode;
use std::time::Instant;

use clap::Parser;
use raven_core::ident::APP_NAME;
use raven_store::RunEnv;
use raven_tui::cli::{Cli, Command};
use raven_tui::theme::{self, Theme};
use raven_tui::{clipboard, runtime, self_test, settings_cli, terminal};

fn var(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|value| !value.is_empty())
}

fn main() -> ExitCode {
    let started = Instant::now();
    let cli = Cli::parse();
    let env = RunEnv::from_process();

    // The move from the v1 folder comes before anything opens ~/.raven (a database made there
    // first would hide the old notes), whatever was asked for.
    let prepared = settings_cli::prepare(&env, &var);
    if cli.self_test {
        if let Err(error) = &prepared {
            println!("{APP_NAME}: {error:#}");
            return ExitCode::FAILURE;
        }
        let report = self_test::run(&env, var);
        print!("{}", report.text);
        return if report.passed { ExitCode::SUCCESS } else { ExitCode::FAILURE };
    }
    let (data, notice) = match prepared {
        Ok(prepared) => prepared,
        Err(error) => {
            eprintln!("{APP_NAME}: {error:#}");
            return ExitCode::FAILURE;
        }
    };
    if let Some(Command::Settings { action }) = cli.command {
        return match settings_cli::run(&data, action, &var) {
            Ok(code) => ExitCode::from(code),
            Err(error) => {
                eprintln!("{APP_NAME}: {error:#}");
                ExitCode::FAILURE
            }
        };
    }
    if var("RAVEN_HEADLESS").as_deref() == Some("1") {
        eprintln!(
            "{APP_NAME}: RAVEN_HEADLESS=1 — not taking over the terminal (only --self-test runs headless)"
        );
        return ExitCode::from(2);
    }
    if !std::io::stdin().is_terminal() || !std::io::stdout().is_terminal() {
        eprintln!("{APP_NAME}: needs a terminal on stdin and stdout");
        return ExitCode::from(2);
    }

    let result = {
        runtime::run(runtime::Config {
            data,
            theme: {
                let theme = Theme::detect(var("COLORTERM").as_deref());
                if theme::light_background(var("COLORFGBG").as_deref()) {
                    theme.on_light_background()
                } else {
                    theme
                }
            },
            clipboard: clipboard::Mode::detect(var),
            enhanced_keys: terminal::speaks_kitty_keys(var),
            force_panic: var("RAVEN_TUI_FORCE_PANIC").as_deref() == Some("1"),
            stats_file: var("RAVEN_TUI_STATS_FILE").map(Into::into),
            started,
            net: runtime::NetConfig::from_env(var),
            printer: raven_tui::export_worker::Printer::from_env(var),
            graphics: raven_tui::attach::probe::Env::detect(var),
            images: var(raven_tui::attach::probe::MODE_ENV),
            notice,
        })
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{APP_NAME}: {error:#}");
            ExitCode::FAILURE
        }
    }
}
