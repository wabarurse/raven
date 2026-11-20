import { join } from "node:path";

export const MAIN = join(import.meta.dir, "..", "..", "src", "main.ts");

export function binary(): string[] {
  const built = process.env.RAVEN_TUI_TEST_BIN;
  return built !== undefined && built !== "" ? [built] : [process.execPath, MAIN];
}

export type Output = { code: number; stdout: string; stderr: string; signal?: string | null };

export async function runBinary(args: string[], env: Record<string, string>): Promise<Output> {
  const child = Bun.spawn([...binary(), ...args], { env: { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: process.env.HOME ?? "/tmp", BUN_RUNTIME_TRANSPILER_CACHE_PATH: "0", ...env }, stdin: "ignore", stdout: "pipe", stderr: "pipe" });
  const [stdout, stderr, code] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited]);
  return { code, stdout, stderr, signal: child.signalCode === null ? null : String(child.signalCode) };
}

export async function cli(home: string, args: string[], env: Record<string, string> = {}, stdin: string | null = null): Promise<Output> {
  const child = Bun.spawn([...binary(), ...args], {
    env: { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: home, RAVEN_TUI_LEGACY_DIR: join(home, "no-v1-folder"), RAVEN_TUI_LOOPBACK_ONLY: "1", BUN_RUNTIME_TRANSPILER_CACHE_PATH: "0", ...env },
    stdin: stdin === null ? "ignore" : "pipe",
    stdout: "pipe",
    stderr: "pipe",
  });
  if (stdin !== null && child.stdin !== undefined && typeof child.stdin !== "number") {
    await child.stdin.write(stdin);
    await child.stdin.end();
  }
  const [stdout, stderr, code] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited]);
  return { code, stdout, stderr, signal: child.signalCode === null ? null : String(child.signalCode) };
}
