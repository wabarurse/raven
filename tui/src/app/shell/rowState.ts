import type { ScreenId } from "../screens/ids";

export type RowKind = "command" | "search";

export function rowPrompt(kind: RowKind): string {
  return kind === "command" ? ":" : "/";
}

export type RowInput = { kind: RowKind; text: string; back: ScreenId };

export class RowState {
  input: RowInput | null = null;
  history: string[] = [];
  browsing: number | null = null;
}
