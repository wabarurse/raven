import { readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { HttpClient } from "../net/guard";
import { PROD_API_URL, resolveApiUrl } from "../net/server";
import { errorText, err, ok, type Result } from "../result";
import { testConnection } from "../runtime/syncWorker";
import { storeErrorText } from "../store/errors";
import { APP_NAME, DataDir, type RunEnv } from "../store/paths";
import { SCHEMA_VERSION, Store, userVersion } from "../store/repo";
import { defaultSettings, parseSettings, problemText, Secret, type Settings } from "../store/settings";

export type Report = { text: string; passed: boolean };

type Check = Result<string, string>;

function checkStore(data: DataDir): Check {
  const scratch = join(data.root(), `self-test-${String(process.pid)}.db`);
  const tried = ((): Check => {
    const opened = Store.open(scratch);
    if (!opened.ok) {
      return err(storeErrorText(opened.error));
    }
    const store = opened.data;
    try {
      const version = userVersion(store.db);
      if (version !== SCHEMA_VERSION) {
        return err(`schema v${String(version)}, expected v${String(SCHEMA_VERSION)}`);
      }
      const note = store.createNote({});
      if (!note.ok) {
        return err(storeErrorText(note.error));
      }
      const updated = store.updateNote(note.data.id, { content: "self-test \u2713" });
      if (!updated.ok) {
        return err(storeErrorText(updated.error));
      }
      const read = store.getNote(note.data.id);
      if (read === null) {
        return err("the note written was not read back");
      }
      if (read.content !== "self-test \u2713" || read.title !== "new note (1)") {
        return err(`read back ${JSON.stringify(read.title)} / ${JSON.stringify(read.content)}`);
      }
      return ok("");
    } finally {
      store.close();
    }
  })();
  for (const suffix of ["", "-wal", "-shm"]) {
    rmSync(`${scratch}${suffix}`, { force: true });
  }
  if (!tried.ok) {
    return tried;
  }
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    return err(storeErrorText(opened.error));
  }
  const count = opened.data.listNotes().length;
  opened.data.close();
  return ok(`${data.dbPath()} \u00b7 schema v${String(SCHEMA_VERSION)} \u00b7 ${String(count)} notes \u00b7 write, read`);
}

function checkBlobs(dir: string): Check {
  const probe = join(dir, `self-test-${String(process.pid)}`);
  try {
    writeFileSync(probe, "raven");
    if (readFileSync(probe, "utf8") !== "raven") {
      return err("the bytes written were not read back");
    }
    return ok(`${dir} \u00b7 write, read, remove`);
  } catch (e) {
    return err(errorText(e));
  } finally {
    rmSync(probe, { force: true });
  }
}

async function checkGuard(): Promise<Check> {
  const client = new HttpClient("loopbackOnly");
  const r = await client.request(PROD_API_URL, { method: "GET", headers: {}, timeoutMs: 1000 });
  if (r.ok) {
    return err("a request to the production server was not refused");
  }
  if (JSON.stringify(client.blocked()) !== JSON.stringify([PROD_API_URL]) || client.requests() !== 0) {
    return err("the refused request was not recorded");
  }
  return ok("a request leaving loopback is refused and recorded \u00b7 0 requests sent");
}

function checkSettings(path: string): [Check, Settings] {
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch (e) {
    if (e instanceof Error && "code" in e && e.code === "ENOENT") {
      return [ok(`${path} \u00b7 not created yet, the defaults apply`), defaultSettings()];
    }
    return [err(`${path}: ${errorText(e)}`), defaultSettings()];
  }
  const parsed = parseSettings(text);
  return parsed.ok ? [ok(`${path} \u00b7 parses`), parsed.data.settings] : [err(problemText(parsed.error)), defaultSettings()];
}

function checkToken(settings: Settings, envToken: string | null): [Check, Secret] {
  const fromEnv = new Secret(envToken ?? "");
  if (!fromEnv.isEmpty()) {
    return [ok("from RAVEN_API_TOKEN, never written"), fromEnv];
  }
  return [ok(settings.apiToken.isEmpty() ? "none in settings.toml" : "api_token in settings.toml"), settings.apiToken];
}

async function checkPinned(server: string, token: Secret): Promise<Check> {
  const [answer, failed] = await testConnection(new HttpClient("loopbackOnly"), server, token.expose());
  const line = `${server} \u00b7 pinned by RAVEN_TEST_API_URL \u00b7 ${answer}`;
  return failed ? err(line) : ok(line);
}

export async function selfTest(env: RunEnv, v: (name: string) => string | null, version: string): Promise<Report> {
  const checks: [string, Check][] = [];
  const resolved = DataDir.resolve(env);
  const made = resolved.ok ? resolved.data.create() : resolved;
  if (!resolved.ok || !made.ok) {
    checks.push(["data dir", err(made.ok ? "no data dir" : storeErrorText(made.error))]);
  } else {
    const data = resolved.data;
    checks.push(["data dir", ok(data.root())]);
    checks.push(["store", checkStore(data)]);
    checks.push(["blobs", checkBlobs(data.blobsDir())]);
    const [settingsCheck, settings] = checkSettings(data.settingsPath());
    checks.push(["settings", settingsCheck]);
    const pinned = v("RAVEN_TEST_API_URL");
    const server = resolveApiUrl(pinned, settings.serverUrl, v("RAVEN_API_URL"), env.isDev);
    const [tokenCheck, token] = checkToken(settings, v("RAVEN_API_TOKEN"));
    checks.push(["api token", tokenCheck]);
    checks.push(["server", pinned !== null ? await checkPinned(server, token) : ok(`${server} \u00b7 not contacted`)]);
  }
  checks.push(["network guard", await checkGuard()]);
  const passed = checks.every(([, c]) => c.ok);
  let text = `${APP_NAME} ${version} self-test\n`;
  for (const [name, c] of checks) {
    text += `  ${c.ok ? "ok  " : "FAIL"}  ${name.padEnd(14)} ${c.ok ? c.data : c.error}\n`;
  }
  text += passed ? "self-test passed\n" : "self-test FAILED\n";
  return { text, passed };
}
