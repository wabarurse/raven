import type { NoteIndex } from "../../core/knowledge";
import type { FileAsset } from "../../store/repo";
import { defaultSettings, type Settings } from "../../store/settings";
import { defaultViewport, type Viewport } from "./canvas";
import { Canvas } from "./draw";
import { DEFAULT_GRAPH_SETTINGS, EMPTY_MODEL, position, type GraphSettings, type Model } from "./model";

export type Drag = { from: [number, number]; origin: Viewport; node: number | null };

export type Counts = { notes: number; hnotes: number; files: number; tags: number; links: number };

export function settingsOf(graph: Settings["graph"]): [GraphSettings, boolean] {
  const settings: GraphSettings = { ...DEFAULT_GRAPH_SETTINGS, groups: [], scope: graph.scope === "notes" ? "notes" : "all", depth: graph.depth, tags: graph.tags, attachments: graph.attachments, orphans: graph.orphans, labels: graph.labels === 0 ? 0 : 1 };
  return [settings, graph.labels >= 2];
}

export function localOf(base: GraphSettings, focus: string | null): GraphSettings {
  return focus === null ? base : { ...base, scope: "notes", focus: `note:${focus}`, orphans: true, query: "" };
}

export class GraphState {
  settings: GraphSettings;
  base: GraphSettings;
  local: string | null = null;
  allLabels: boolean;
  filter = "";
  matches: boolean[] = [];
  counts: Counts = { notes: 0, hnotes: 0, files: 0, tags: 0, links: 0 };
  model: Model = EMPTY_MODEL;
  xs: Float32Array = new Float32Array(0);
  ys: Float32Array = new Float32Array(0);
  built = false;
  settling = false;
  generation = 0;
  sent: NoteIndex | null = null;
  dirty = false;
  reset = false;
  live = false;
  shown = false;
  view: Viewport = defaultViewport();
  fitPending = true;
  follow = true;
  focused: string | null = null;
  hovered: string | null = null;
  drag: Drag | null = null;
  lastClick: [number, number] | null = null;
  canvas = new Canvas();
  seenFiles: FileAsset[] | null = null;

  constructor() {
    const [settings, allLabels] = settingsOf(defaultSettings().graph);
    this.settings = settings;
    this.base = settings;
    this.allLabels = allLabels;
  }

  lit(): number | null {
    const id = this.hovered ?? this.focused;
    return id === null ? null : position(this.model, id);
  }

  focusedNode(): number | null {
    return this.focused === null ? null : position(this.model, this.focused);
  }

  matching(): number {
    return this.matches.length === 0 ? this.model.graph.nodes.length : this.matches.filter((m) => m).length;
  }
}
