import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { err, ok, type Result } from "../result";
import { type StoreError } from "./errors";
import { createDirOwnerOnly, tighten } from "./fsx";

export const APP_NAME = "raven-tui";
export const RAVEN_DIR = ".raven";
export const LEGACY_DATA_DIR_ID = "com.twozero.tui";
export const VAULT_NAME = "raven";

export type RunEnv = { userDataDir: string | null; isDev: boolean; legacyDir: string | null };

const Var = z.string().min(1).optional();

export function envVar(name: string): string | null {
  const parsed = Var.safeParse(process.env[name]);
  return parsed.success && parsed.data !== undefined ? parsed.data : null;
}

export function runEnvFromProcess(): RunEnv {
  return {
    userDataDir: envVar("RAVEN_USER_DATA_DIR"),
    isDev: envVar("IS_DEV") === "true",
    legacyDir: envVar("RAVEN_TUI_LEGACY_DIR"),
  };
}

export function legacyDir(env: RunEnv): string | null {
  if (env.legacyDir !== null) {
    return env.legacyDir;
  }
  if (env.userDataDir !== null) {
    return null;
  }
  const home = homedir();
  if (process.platform === "darwin") {
    return join(home, "Library", "Application Support", LEGACY_DATA_DIR_ID);
  }
  const xdg = envVar("XDG_DATA_HOME");
  return join(xdg ?? join(home, ".local", "share"), APP_NAME);
}

export class DataDir {
  readonly base: string;
  readonly isDev: boolean;

  constructor(base: string, isDev: boolean) {
    this.base = base;
    this.isDev = isDev;
  }

  static resolve(env: RunEnv): Result<DataDir, StoreError> {
    if (env.userDataDir !== null) {
      return ok(new DataDir(env.userDataDir, env.isDev));
    }
    const home = homedir();
    if (home === "") {
      return err({ t: "noDataDir" });
    }
    return ok(new DataDir(join(home, RAVEN_DIR), env.isDev));
  }

  create(): Result<null, StoreError> {
    for (const dir of [this.base, this.root(), this.blobsDir()]) {
      const r = createDirOwnerOnly(dir);
      if (!r.ok) {
        return r;
      }
    }
    return ok(null);
  }

  root(): string {
    return this.isDev ? join(this.base, "dev") : this.base;
  }

  dbPath(): string {
    return join(this.root(), "raven.db");
  }

  blobsDir(): string {
    return join(this.root(), "blobs");
  }

  stderrLogPath(): string {
    return join(this.root(), "logs", "raven-tui.log");
  }

  settingsPath(): string {
    return join(this.root(), "settings.toml");
  }

  statePath(): string {
    return join(this.root(), "state.json");
  }

  undoDir(): string {
    return join(this.root(), "undo");
  }

  locksDir(): string {
    return join(this.root(), "locks");
  }

  syncLockPath(): string {
    return join(this.locksDir(), "sync");
  }

  syncStatusPath(): string {
    return join(this.locksDir(), "sync-status.json");
  }

  secureDbFiles(): void {
    for (const suffix of ["", "-wal", "-shm"]) {
      const path = `${this.dbPath()}${suffix}`;
      if (existsSync(path)) {
        tighten(path, false);
      }
    }
  }
}
