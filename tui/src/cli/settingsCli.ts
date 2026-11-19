import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { effective, editorCommand, type SettingsEnv } from "../app/settings";
import { forDev, HttpClient, policyFromEnv } from "../net/guard";
import { apiBase, KEY_ENV, NO_KEY, OpenAi, TEST_URL_ENV } from "../net/openai";
import { err, ok, type Result } from "../result";
import { testConnection } from "../runtime/syncWorker";
import { storeErrorText } from "../store/errors";
import { migrateIfNeeded, reportLine, stepNamed } from "../store/migrate";
import { APP_NAME, DataDir, type RunEnv } from "../store/paths";
import { createIfMissing, isSecret, problemText, Secret, SettingsFile, setSetting } from "../store/settings";

export const KILL_AT_ENV = "RAVEN_TUI_MIGRATION_KILL_AT";

export type Variable = (name: string) => string | null;

export function prepare(env: RunEnv, variable: Variable): Result<[DataDir, string | null], string> {
  const data = DataDir.resolve(env);
  if (!data.ok) {
    return err(storeErrorText(data.error));
  }
  const killName = env.legacyDir === null ? null : variable(KILL_AT_ENV);
  const killAt = killName === null ? null : stepNamed(killName);
  const outcome = migrateIfNeeded(env, data.data.base, (step) => {
    if (step === killAt) {
      process.kill(process.pid, "SIGKILL");
    }
    return ok(null);
  });
  if (!outcome.ok) {
    return err(storeErrorText(outcome.error));
  }
  const o = outcome.data;
  let line: string | null = null;
  if (o.t === "migrated") {
    line = [reportLine(o.report), ...o.report.notes].join(" · ");
  } else if (o.t === "finished") {
    line = `finished moving raven-tui's data; the old folder is kept as ${o.keptAs}`;
  }
  if (line !== null) {
    process.stderr.write(`${APP_NAME}: ${line}\n`);
  }
  return ok([data.data, line]);
}

export function settingsEnv(variable: Variable, dev: boolean): SettingsEnv {
  const secret = (name: string): Secret | null => {
    const v = variable(name);
    const s = v === null ? null : new Secret(v);
    return s !== null && !s.isEmpty() ? s : null;
  };
  return { testApiUrl: variable("RAVEN_TEST_API_URL"), envApiUrl: variable("RAVEN_API_URL"), envToken: secret("RAVEN_API_TOKEN"), dev, envOpenaiKey: secret(KEY_ENV) };
}

export type SettingsAction = { t: "path" } | { t: "set"; key: string; value: string } | { t: "check" } | { t: "edit" };

export async function run(data: DataDir, action: SettingsAction, variable: Variable): Promise<Result<number, string>> {
  const made = data.create();
  if (!made.ok) {
    return err(storeErrorText(made.error));
  }
  const path = data.settingsPath();
  const created = createIfMissing(path);
  if (!created.ok) {
    return err(storeErrorText(created.error));
  }
  if (action.t === "path") {
    process.stdout.write(`${path}\n`);
    return ok(0);
  }
  if (action.t === "set") {
    const value = action.value === "-" ? readFileSync(0, "utf8") : action.value;
    const set = setSetting(path, action.key, value.trim());
    if (!set.ok) {
      process.stderr.write(`${APP_NAME}: ${set.error}\n`);
      return ok(1);
    }
    process.stdout.write(`${action.key} = ${isSecret(action.key) ? "(hidden)" : value.trim()} · ${path}\n`);
    return ok(0);
  }
  if (action.t === "check") {
    return check(data, variable);
  }
  const [program, ...args] = editorCommand(variable);
  const status = spawnSync(program ?? "vi", [...args, path], { stdio: "inherit" });
  const opened = SettingsFile.open(path);
  if (!opened.ok) {
    return err(storeErrorText(opened.error));
  }
  for (const n of opened.data[1].notices) {
    process.stderr.write(`${n}\n`);
  }
  return ok(status.status !== 0 || opened.data[1].problem !== null ? 1 : 0);
}

async function check(data: DataDir, variable: Variable): Promise<Result<number, string>> {
  const path = data.settingsPath();
  const opened = SettingsFile.open(path);
  if (!opened.ok) {
    return err(storeErrorText(opened.error));
  }
  const [file, loaded] = opened.data;
  const out = (line: string): boolean => process.stdout.write(`${line}\n`);
  let failed = false;
  if (loaded.problem !== null) {
    out(`FAIL  settings  ${problemText(loaded.problem)}`);
    failed = true;
  } else {
    out(`ok    settings  ${path}`);
    loaded.notices.forEach((n) => out(`      settings  ${n}`));
  }
  const env = settingsEnv(variable, data.isDev);
  const eff = effective(env, file.current);
  const testOpenai = variable(TEST_URL_ENV);
  const pinned = env.testApiUrl !== null || testOpenai !== null;
  const http = new HttpClient(forDev(pinned ? "loopbackOnly" : policyFromEnv(), data.isDev));
  const [answer, error] = await testConnection(http, eff.server, eff.token.expose());
  out(`${error ? "FAIL" : "ok  "}  server    ${eff.server} · ${answer}${eff.tokenFromEnv ? " (token from RAVEN_API_TOKEN)" : ""}`);
  failed = failed || error;
  const refine = eff.refine;
  if (refine.key.isEmpty()) {
    out(`      openai    no openai_api_key yet · refine needs one (${NO_KEY})`);
  } else {
    const keyFrom = eff.refineKeyFromEnv ? " (key from OPENAI_API_KEY)" : "";
    const checked = await new OpenAi(http, apiBase(testOpenai)).checkKey(refine.key, refine.model);
    if (checked.ok) {
      out(`ok    openai    ${refine.model} · the key works${keyFrom}`);
    } else {
      out(`FAIL  openai    ${refine.model} · ${checked.error}${keyFrom}`);
      failed = true;
    }
  }
  return ok(failed ? 1 : 0);
}
