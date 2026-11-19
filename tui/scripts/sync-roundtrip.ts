import { randomBytes } from "node:crypto";
import { createWriteStream, existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const here = dirname(import.meta.path);
const tui = join(here, "..");
const repo = join(tui, "..");
const say = (text: string): void => {
  process.stdout.write(`test:tui:sync · ${text}\n`);
};

const project = `raven-tui-sync-${process.pid}-${randomBytes(3).toString("hex")}`;
const composeArgs = ["compose", "-p", project, "-f", join(repo, "docker-compose.dev.yml")];
const composeEnv = { ...process.env, DEV_PG_PORT: "0", DEV_MINIO_PORT: "0", DEV_MINIO_CONSOLE_PORT: "0" };
const work = mkdtempSync(join(tmpdir(), "raven-tui-sync-"));
const apiLog = join(work, "api.log");
let api: Bun.Subprocess | null = null;
let stackStarted = false;
let tornDown = false;

function docker(args: string[], quiet = true): string {
  const r = Bun.spawnSync(["docker", ...args], { env: composeEnv, stdout: "pipe", stderr: quiet ? "pipe" : "inherit" });
  if (r.exitCode !== 0) {
    throw new Error(`docker ${args.join(" ")} failed: ${new TextDecoder().decode(r.stderr)}`);
  }
  return new TextDecoder().decode(r.stdout);
}

function teardown(): void {
  if (tornDown) {
    return;
  }
  tornDown = true;
  if (api !== null && api.exitCode === null) {
    api.kill("SIGTERM");
  }
  if (stackStarted) {
    try {
      docker([...composeArgs, "down", "-v", "--remove-orphans"]);
      const left = docker(["ps", "-aq", "--filter", `label=com.docker.compose.project=${project}`]).trim();
      const volumes = docker(["volume", "ls", "-q", "--filter", `label=com.docker.compose.project=${project}`]).trim();
      if (left !== "" || volumes !== "") {
        process.stderr.write(`test:tui:sync · LEFT BEHIND in project ${project}: containers [${left}] volumes [${volumes}]\n`);
        process.exitCode = 1;
      } else {
        say(`dev stack ${project} removed (containers and volumes)`);
      }
    } catch (e) {
      process.stderr.write(`test:tui:sync · could not remove the dev stack: docker compose -p ${project} down -v --remove-orphans\n${String(e)}\n`);
      process.exitCode = 1;
    }
  }
  rmSync(work, { recursive: true, force: true });
}

for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] satisfies NodeJS.Signals[]) {
  process.on(signal, () => {
    teardown();
    process.exit(130);
  });
}

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      const port = address !== null && typeof address === "object" ? address.port : 0;
      server.close(() => resolve(port));
    });
  });
}

function loopbackPort(service: string, containerPort: number): number {
  const published = docker([...composeArgs, "port", service, String(containerPort)]).trim();
  const match = /^127\.0\.0\.1:(\d+)$/u.exec(published);
  if (match === null) {
    throw new Error(`${service} is published at ${published}, not on 127.0.0.1`);
  }
  return Number(match[1]);
}

async function bunTest(label: string, files: string[], env: Record<string, string | undefined>): Promise<number> {
  say(`${label}: bun test ${files.join(" ")}`);
  const child = Bun.spawn([process.execPath, "test", ...files], { cwd: tui, env, stdout: "inherit", stderr: "pipe" });
  const err = await new Response(child.stderr).text();
  process.stderr.write(err);
  const code = await child.exited;
  const passed = Number(/^\s*(\d+) pass/mu.exec(err)?.[1] ?? "0");
  const skipped = Number(/^\s*(\d+) skip/mu.exec(err)?.[1] ?? "0");
  if (code !== 0 || skipped > 0) {
    throw new Error(`${label} failed (exit ${code}, ${skipped} skipped)`);
  }
  return passed;
}

async function waitHealthy(url: string): Promise<void> {
  const deadline = Date.now() + 90_000;
  for (;;) {
    if (api !== null && api.exitCode !== null) {
      throw new Error(`the API exited (${api.exitCode}) before it was healthy`);
    }
    const healthy = await fetch(`${url}/health`).then(
      (r) => r.ok,
      () => false,
    );
    if (healthy) {
      return;
    }
    if (Date.now() > deadline) {
      throw new Error("the API did not become healthy in 90s");
    }
    await Bun.sleep(200);
  }
}

async function main(): Promise<void> {
  say(`starting the dev stack as project ${project}`);
  stackStarted = true;
  docker([...composeArgs, "up", "-d", "--wait"], false);
  const pgPort = loopbackPort("postgres", 5432);
  const minioPort = loopbackPort("minio", 9000);
  say(`postgres on 127.0.0.1:${pgPort}, minio on 127.0.0.1:${minioPort}`);
  const apiBinary = join(work, "raven-api");
  const built = Bun.spawnSync(["go", "build", "-o", apiBinary, "./cmd/api"], { cwd: join(repo, "backend"), stdout: "inherit", stderr: "inherit" });
  if (built.exitCode !== 0) {
    throw new Error("go build ./cmd/api failed");
  }
  const port = await freePort();
  const apiUrl = `http://127.0.0.1:${port}`;
  const token = `tui-sync-${randomBytes(18).toString("hex")}`;
  const minio = `http://127.0.0.1:${minioPort}`;
  const log = createWriteStream(apiLog);
  api = Bun.spawn([apiBinary], {
    cwd: work,
    env: {
      PATH: process.env.PATH ?? "",
      HOME: work,
      IS_DEV: "true",
      PORT: String(port),
      DATABASE_URL: `postgres://twozero:twozero@127.0.0.1:${pgPort}/twozero?sslmode=disable`,
      S3_ENDPOINT: minio,
      S3_PUBLIC_ENDPOINT: minio,
      S3_ACCESS_KEY: "twozero",
      S3_SECRET_KEY: "twozero123",
      S3_BUCKET: "twozero2",
      API_PUBLIC_BASE_URL: apiUrl,
      RAVEN_API_TOKEN: token,
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  for (const stream of [api.stdout, api.stderr]) {
    if (stream instanceof ReadableStream) {
      void (async (): Promise<void> => {
        for await (const chunk of stream) {
          log.write(chunk);
        }
      })();
    }
  }
  await waitHealthy(apiUrl);
  const closed = await fetch(`${apiUrl}/api/sync/pull?cursor=0`);
  const open = await fetch(`${apiUrl}/api/sync/pull?cursor=0`, { headers: { Authorization: `Bearer ${token}` } });
  if (closed.status !== 401 || open.status !== 200) {
    throw new Error(`the API at ${apiUrl} answered ${closed.status} without the token and ${open.status} with it (wanted 401 and 200)`);
  }
  const body = await open.text();
  if (!/"notes":\[\]/u.test(body) || !/"files":\[\]/u.test(body)) {
    throw new Error("the dev stack is not empty: this is not a database this run created");
  }
  say(`API on ${apiUrl} (token required, database empty)`);
  const env: Record<string, string | undefined> = { ...process.env };
  for (const name of ["RAVEN_API_URL", "RAVEN_API_TOKEN", "IS_DEV", "VITE_API_URL"]) {
    env[name] = undefined;
  }
  Object.assign(env, {
    RAVEN_TEST_API_URL: apiUrl,
    SYNC_TEST_API_URL: apiUrl,
    SYNC_TEST_API_TOKEN: token,
    RAVEN_TUI_SECOND_CLIENT: join(repo, "scripts", "tui-sync", "second-client.ts"),
    RAVEN_TUI_LOOPBACK_ONLY: "1",
  });
  const engines = await bunTest("engine against engine", ["test/devstack"], env);
  const binary = await bunTest("the real binary", ["test/pty/roundtrip.test.ts"], env);
  if (engines < 7 || binary < 1) {
    throw new Error(`expected 6 engine round trips (+1 origin check) and 1 on the binary, ran ${engines} and ${binary}`);
  }
  const lines = existsSync(apiLog) ? readFileSync(apiLog, "utf8").split("\n") : [];
  const served = (path: string): number => lines.filter((l) => l.includes(path)).length;
  say(`server log: ${served("/api/sync/push")} pushes, ${served("/api/sync/pull")} pulls, ${lines.filter((l) => / - 401 /u.test(l)).length} rejected (401)`);
  say(`PASS — ${engines - 1} engine round trips, ${binary} on the real binary, all on ${apiUrl}`);
}

try {
  await main();
} catch (e) {
  process.stderr.write(`test:tui:sync · FAIL — ${e instanceof Error ? e.message : String(e)}\n`);
  if (existsSync(apiLog)) {
    process.stderr.write(`--- last lines of the API log ---\n${readFileSync(apiLog, "utf8").split("\n").slice(-25).join("\n")}\n`);
  }
  process.exitCode = 1;
} finally {
  teardown();
}
