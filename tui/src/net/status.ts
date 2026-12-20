export type Status = "idle" | "pulling" | "pushing" | "pending" | "error";
export const UNREACHABLE_TEXT = "can't reach server \u2014 on tailscale?";
export type ErrorKind = "token" | "unreachable" | "other";
export type Progress = { done: number; total: number };

export type Observer = {
  setStatus(status: Status, kind: ErrorKind | null): void;
  setProgress(progress: Progress | null): void;
  markSynced(at: number): void;
  remoteChanged(): void;
};

export function errorLabel(kind: ErrorKind | null): string | null {
  if (kind === "token") {
    return "api token rejected";
  }
  if (kind === "unreachable") {
    return UNREACHABLE_TEXT;
  }
  if (kind === "other") {
    return "sync failed";
  }
  return null;
}

export class StatusStore implements Observer {
  status: Status = "pending";
  errorKind: ErrorKind | null = null;
  progress: Progress | null = null;
  lastSyncedAt: number | null = null;
  private listeners = new Map<number, () => void>();
  private nextListener = 0;

  private notify(): void {
    for (const l of this.listeners.values()) {
      l();
    }
  }

  set(next: Status, kind: ErrorKind | null): boolean {
    const nextKind = next === "error" ? (kind ?? "other") : null;
    if (next === this.status && nextKind === this.errorKind) {
      return false;
    }
    this.status = next;
    this.errorKind = nextKind;
    if (next !== "pulling" && next !== "pushing") {
      this.progress = null;
    }
    this.notify();
    return true;
  }

  errorLabel(): string | null {
    return errorLabel(this.errorKind);
  }

  setStatus(status: Status, kind: ErrorKind | null): void {
    this.set(status, kind);
  }

  setProgress(next: Progress | null): void {
    if ((this.progress === null && next === null) || (this.progress !== null && next !== null && this.progress.done === next.done && this.progress.total === next.total)) {
      return;
    }
    this.progress = next;
    this.notify();
  }

  markSynced(at: number): void {
    this.lastSyncedAt = at;
    this.notify();
  }

  remoteChanged(): void {
    void 0;
  }

  subscribe(listener: () => void): number {
    this.nextListener += 1;
    this.listeners.set(this.nextListener, listener);
    return this.nextListener;
  }

  unsubscribe(id: number): void {
    this.listeners.delete(id);
  }
}
