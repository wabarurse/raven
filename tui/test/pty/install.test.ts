import { expect, test } from "bun:test";
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";

const repo = join(import.meta.dir, "..", "..", "..");
const BUILT = process.env.RAVEN_TUI_TEST_BIN ?? "";

const filesUnder = (root: string): string[] => {
  const found: string[] = [];
  const walk = (dir: string): void => {
    for (const name of readdirSync(dir)) {
      const path = join(dir, name);
      if (statSync(path).isDirectory()) {
        walk(path);
      } else {
        found.push(relative(root, path));
      }
    }
  };
  walk(root);
  return found.sort();
};

test.if(BUILT !== "")("make install-tui puts one binary in BINDIR and touches nothing else (RAVEN_TUI_TEST_BIN)", () => {
  const home = mkdtempSync(join(tmpdir(), "raven-install-"));
  try {
    const run = (bindir: string | null): string => {
      const out = Bun.spawnSync(["make", "-s", "-C", repo, "install-tui", ...(bindir === null ? [] : [`BINDIR=${bindir}`])], {
        env: { HOME: home, PATH: "/usr/bin:/bin", RAVEN_TUI_INSTALL_FROM: BUILT },
      });
      expect(out.exitCode).toBe(0);
      return new TextDecoder().decode(out.stdout);
    };
    let said = run(null);
    const installed = join(home, ".local", "bin", "raven-tui");
    expect(said).toContain(`at ${installed}`);
    expect(said).toContain("is not on your PATH");
    expect(filesUnder(home)).toEqual([join(".local", "bin", "raven-tui")]);
    expect(statSync(installed).mode & 0o777).toBe(0o755);
    expect(Buffer.from(readFileSync(installed)).equals(Buffer.from(readFileSync(BUILT)))).toBe(true);
    const version = Bun.spawnSync([installed, "--version"], { env: { BUN_RUNTIME_TRANSPILER_CACHE_PATH: "0", PATH: "/usr/bin:/bin" } });
    expect(new TextDecoder().decode(version.stdout).startsWith("raven-tui ")).toBe(true);
    said = run("~/bin");
    expect(said).toContain(`at ${join(home, "bin", "raven-tui")}`);
    run(null);
    expect(filesUnder(home)).toEqual([join(".local", "bin", "raven-tui"), join("bin", "raven-tui")]);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}, 120_000);
