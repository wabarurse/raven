import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export class TempData {
  readonly path: string;

  constructor() {
    this.path = mkdtempSync(join(tmpdir(), "raven-tui-test-"));
  }

  dbPath(): string {
    return join(this.path, "raven.db");
  }

  remove(): void {
    rmSync(this.path, { recursive: true, force: true });
  }
}
