import { prepare, run as runSettings, settingsEnv, type SettingsAction } from "./cli/settingsCli";
import { policyFromEnv } from "./net/guard";
import { TEST_URL_ENV } from "./net/openai";
import { run } from "./runtime/run";
import { APP_NAME, runEnvFromProcess } from "./store/paths";
import { selfTest } from "./cli/selfTest";
import { lightBackground, Theme } from "./view/theme";

const VERSION = "0.2.0";

const HELP = `raven notes in a terminal

Usage: ${APP_NAME} [OPTIONS] [COMMAND]

Commands:
  settings  

Options:
      --self-test  
  -h, --help       Print help
  -V, --version    Print version

Files:
  ~/.raven/settings.toml  the server, its api token, the openai key, refine, display, graph
  ~/.raven/raven.db       the notes (dev runs use ~/.raven/dev/)

Environment (wins for its run, never written):
  RAVEN_API_URL         the server, instead of server_url
  RAVEN_API_TOKEN       the api token, instead of api_token
  RAVEN_USER_DATA_DIR   keep everything in this directory instead of ~/.raven
  IS_DEV=true           use ~/.raven/dev/ and the local server; never the production one
  RAVEN_TEST_API_URL    pin the server to a loopback address (self-test, headless runs)
  RAVEN_HEADLESS=1      never take over the terminal; only --self-test and settings run
`;

function variable(name: string): string | null {
  const v = process.env[name];
  return v === undefined || v === "" ? null : v;
}

function settingsAction(args: string[]): SettingsAction | string {
  const [sub, ...rest] = args;
  if (sub === undefined) {
    return { t: "edit" };
  }
  if (sub === "path" && rest.length === 0) {
    return { t: "path" };
  }
  if (sub === "check" && rest.length === 0) {
    return { t: "check" };
  }
  if (sub === "set" && rest.length === 2) {
    return { t: "set", key: rest[0] ?? "", value: rest[1] ?? "" };
  }
  return `unexpected arguments: settings ${args.join(" ")}`;
}

async function main(): Promise<number> {
  const started = performance.now();
  const args = process.argv.slice(2);
  if (args.includes("-h") || args.includes("--help")) {
    process.stdout.write(HELP);
    return 0;
  }
  if (args.includes("-V") || args.includes("--version")) {
    process.stdout.write(`${APP_NAME} ${VERSION}\n`);
    return 0;
  }
  const env = runEnvFromProcess();
  const prepared = prepare(env, variable);
  if (args[0] === "--self-test") {
    if (!prepared.ok) {
      process.stdout.write(`${APP_NAME}: ${prepared.error}\n`);
      return 1;
    }
    const report = await selfTest(env, variable, VERSION);
    process.stdout.write(report.text);
    return report.passed ? 0 : 1;
  }
  if (!prepared.ok) {
    process.stderr.write(`${APP_NAME}: ${prepared.error}\n`);
    return 1;
  }
  const [data, notice] = prepared.data;
  if (args[0] === "settings") {
    const action = settingsAction(args.slice(1));
    if (typeof action === "string") {
      process.stderr.write(`${APP_NAME}: ${action}\n`);
      return 2;
    }
    const done = await runSettings(data, action, variable);
    if (!done.ok) {
      process.stderr.write(`${APP_NAME}: ${done.error}\n`);
      return 1;
    }
    return done.data;
  }
  if (args.length > 0) {
    process.stderr.write(`${APP_NAME}: unexpected argument '${args[0] ?? ""}'\n`);
    return 2;
  }
  if (variable("RAVEN_HEADLESS") === "1") {
    process.stderr.write(`${APP_NAME}: RAVEN_HEADLESS=1 — not taking over the terminal (only --self-test runs headless)\n`);
    return 2;
  }
  if (process.stdin.isTTY !== true || process.stdout.isTTY !== true) {
    process.stderr.write(`${APP_NAME}: needs a terminal on stdin and stdout\n`);
    return 2;
  }
  const detected = Theme.detect(variable("COLORTERM"));
  const theme = lightBackground(variable("COLORFGBG")) ? detected.onLightBackground() : detected;
  const fatal = await run({
    data,
    theme,
    env: settingsEnv(variable, data.isDev),
    policy: variable("RAVEN_TEST_API_URL") !== null || variable(TEST_URL_ENV) !== null ? "loopbackOnly" : policyFromEnv(),
    testOpenaiUrl: variable(TEST_URL_ENV),
    notice,
    started,
    statsFile: variable("RAVEN_TUI_STATS_FILE"),
    forcePanic: variable("RAVEN_TUI_FORCE_PANIC") === "1",
  });
  if (fatal !== null) {
    process.stderr.write(`${APP_NAME}: ${fatal}\n`);
    return 1;
  }
  return 0;
}

main().then(
  (code) => process.exit(code),
  (e: unknown) => {
    process.stderr.write(`${APP_NAME}: ${e instanceof Error ? e.message : String(e)}\n`);
    process.exit(1);
  },
);
