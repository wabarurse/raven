import { RefineManager, type RefineWork } from "../../core/refineManager";
import { Secret } from "../../store/settings";
import { DEFAULT_EFFORT, MODEL_ID, type Usage } from "../../net/openai";

export const WRITE_FIRST = "write something first — refine organizes the text already in the note.";
export const HIGHLIGHT_MORE = "highlight a sentence or more — a few words give the model too little to work with.";
export const SHIMMER_STEP_MS = 100;
export const SHIMMER_SWEEP_MS = 1400;

export type RefineConfig = { key: Secret; model: string; effort: string };

export function defaultConfig(): RefineConfig {
  return { key: new Secret(), model: MODEL_ID, effort: DEFAULT_EFFORT };
}

export function sameConfig(a: RefineConfig, b: RefineConfig): boolean {
  return a.key.equals(b.key) && a.model === b.model && a.effort === b.effort;
}

export type RefineSetup = { config: RefineConfig; fromEnv: boolean };

export type RefineRequest = { t: "run"; work: RefineWork } | { t: "cancel"; run: number } | { t: "configure"; config: RefineConfig };

export type RefineEvent =
  | { t: "progress"; run: number; progress: number; text: string }
  | { t: "loaded"; run: number; result: { ok: true } | { ok: false; error: string } }
  | { t: "finished"; run: number; result: { ok: true; data: string } | { ok: false; error: string }; usage: Usage };

export class RefineAppState {
  manager = new RefineManager(MODEL_ID);
  keyFromEnv = false;
  config: RefineConfig = defaultConfig();
  usageOf = new Map<string, Usage>();
  runs = new Map<number, string>();
  phases = new Map<string, string>();
  seenRevision = 0;
  shimmerStep = 0;

  usage(noteId: string): Usage | null {
    return this.usageOf.get(noteId) ?? null;
  }
}
