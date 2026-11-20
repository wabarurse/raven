export const PUSH_DEBOUNCE_MS = 1500;
export const DEFAULT_INTERVAL_MS = 30_000;

export class Scheduler {
  readonly intervalMs: number;
  private syncing = false;
  private pushAt: number | null = null;
  private intervalAt: number | null = null;

  constructor(intervalMs = DEFAULT_INTERVAL_MS) {
    this.intervalMs = intervalMs;
  }

  start(now: number): boolean {
    this.intervalAt = now + this.intervalMs;
    return this.syncNow();
  }

  isStarted(): boolean {
    return this.intervalAt !== null;
  }

  stop(): void {
    this.intervalAt = null;
    this.pushAt = null;
  }

  syncNow(): boolean {
    const was = this.syncing;
    this.syncing = true;
    return !was;
  }

  finished(): void {
    this.syncing = false;
  }

  isSyncing(): boolean {
    return this.syncing;
  }

  kickPush(now: number): boolean {
    this.pushAt = now + PUSH_DEBOUNCE_MS;
    return !this.syncing;
  }

  nextDeadline(): number | null {
    if (this.pushAt !== null && this.intervalAt !== null) {
      return Math.min(this.pushAt, this.intervalAt);
    }
    return this.pushAt ?? this.intervalAt;
  }

  tick(now: number): boolean {
    let due = false;
    if (this.pushAt !== null && this.pushAt <= now) {
      this.pushAt = null;
      due = true;
    }
    if (this.intervalAt !== null && this.intervalAt <= now) {
      this.intervalAt = now + this.intervalMs;
      due = true;
    }
    return due && this.syncNow();
  }
}
