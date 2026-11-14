//! raven-tui — the binary. Everything lives in the library; this parses the command line and
//! picks between the app and the self-test.

use std::io::IsTerminal;
use std::process::ExitCode;
use std::time::Instant;

use clap::Parser;
use raven_core::ident::APP_NAME;
use raven_store::{DataDir, RunEnv};
use raven_tui::cli::Cli;
use raven_tui::{clipboard, runtime, self_test, terminal, theme::Theme};

fn var(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|value| !value.is_empty())
}

fn main() -> ExitCode {
    let started = Instant::now();
    let cli = Cli::parse();
    let env = RunEnv::from_process();

    if cli.self_test {
        let report = self_test::run(&env, var);
        print!("{}", report.text);
        return if report.passed { ExitCode::SUCCESS } else { ExitCode::FAILURE };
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

    // mockup-pick (throwaway): the design gallery, on sample data in a temp data dir.
    if cli.mockup_pick {
        return match raven_tui::mockup::run(started, var) {
            Ok(()) => ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("{APP_NAME}: {error:#}");
                ExitCode::FAILURE
            }
        };
    }

    let result = DataDir::resolve(&env).map_err(anyhow::Error::from).and_then(|data| {
        runtime::run(runtime::Config {
            data,
            theme: Theme::detect(var("COLORTERM").as_deref()),
            clipboard: clipboard::Mode::detect(var),
            enhanced_keys: terminal::speaks_kitty_keys(var),
            force_panic: var("RAVEN_TUI_FORCE_PANIC").as_deref() == Some("1"),
            stats_file: var("RAVEN_TUI_STATS_FILE").map(Into::into),
            started,
            net: runtime::NetConfig::from_env(var),
            printer: raven_tui::export_worker::Printer::from_env(var),
            graphics: raven_tui::attach::probe::Env::read(var),
            images: var(raven_tui::attach::probe::MODE_ENV),
            lens: None,
        })
    });
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{APP_NAME}: {error:#}");
            ExitCode::FAILURE
        }
    }
}
