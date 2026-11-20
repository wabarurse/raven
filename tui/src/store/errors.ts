export type StoreError =
  | { t: "sqlite"; message: string }
  | { t: "io"; path: string; message: string }
  | { t: "json"; path: string; message: string }
  | { t: "noDataDir" }
  | { t: "newerSchema"; found: number; known: number }
  | { t: "legacyInUse"; path: string }
  | { t: "migration"; message: string }
  | { t: "migrationUnfinished"; message: string };

export function storeErrorText(e: StoreError): string {
  switch (e.t) {
    case "sqlite":
      return `database: ${e.message}`;
    case "io":
      return `${e.path}: ${e.message}`;
    case "json":
      return `${e.path} is not valid JSON: ${e.message}`;
    case "noDataDir":
      return "no home directory to keep notes in; set RAVEN_USER_DATA_DIR";
    case "newerSchema":
      return `this database was written by a newer raven (schema v${String(e.found)}; this build knows v${String(e.known)}). update raven-tui.`;
    case "legacyInUse":
      return `raven-tui is still running from the old folder (${e.path}); quit it, then start again to move the notes to ~/.raven`;
    case "migration":
      return `the notes were not moved to ~/.raven yet: ${e.message}. the old folder was not changed; the next start tries again (set RAVEN_USER_DATA_DIR to another folder to start without them meanwhile).`;
    case "migrationUnfinished":
      return `the notes are in ~/.raven now, but the old folder was not renamed yet: ${e.message}. nothing was lost; the next start finishes it.`;
  }
}

export function ioError(path: string, e: unknown): StoreError {
  return { t: "io", path, message: ioMessage(e) };
}

export function ioMessage(e: unknown): string {
  if (e instanceof Error) {
    const code = "code" in e && typeof e.code === "string" ? e.code : "";
    if (code === "ENOENT") {
      return "No such file or directory (os error 2)";
    }
    if (code === "EACCES") {
      return "Permission denied (os error 13)";
    }
    if (code === "EEXIST") {
      return "File exists (os error 17)";
    }
    return e.message;
  }
  return String(e);
}
