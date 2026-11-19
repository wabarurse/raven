import type { CommandSpec } from "../commands/core";
import type { App } from "../app";
import type { Command } from "../event";
import { open as openRow } from "../shell/row";
import { escape, FAST, open, pan, recenter, zoom } from "./flow";
import { focusStep, focusToward, openFocused, unfocus } from "./focus";

function only(change: (app: App) => void): (app: App) => Command[] {
  return (app) => {
    change(app);
    return [];
  };
}

function spec(id: string, title: string, run: (app: App) => Command[]): CommandSpec {
  return { id, title, run };
}

export const GRAPH_COMMANDS: readonly CommandSpec[] = [
  spec("graph.open", "the graph", open),
  spec("graph.escape", "leave the node, else back", escape),
  spec("graph.pan_left", "pan left", only((a) => pan(a, -1, 0))),
  spec("graph.pan_right", "pan right", only((a) => pan(a, 1, 0))),
  spec("graph.pan_up", "pan up", only((a) => pan(a, 0, -1))),
  spec("graph.pan_down", "pan down", only((a) => pan(a, 0, 1))),
  spec("graph.pan_left_fast", "pan left, faster", only((a) => pan(a, -FAST, 0))),
  spec("graph.pan_right_fast", "pan right, faster", only((a) => pan(a, FAST, 0))),
  spec("graph.pan_up_fast", "pan up, faster", only((a) => pan(a, 0, -FAST))),
  spec("graph.pan_down_fast", "pan down, faster", only((a) => pan(a, 0, FAST))),
  spec("graph.zoom_in", "zoom in", only((a) => zoom(a, 1))),
  spec("graph.zoom_out", "zoom out", only((a) => zoom(a, -1))),
  spec("graph.recenter", "recentre", only(recenter)),
  spec("graph.focus_next", "the next node (most links first)", only((a) => focusStep(a, 1))),
  spec("graph.focus_previous", "the previous node", only((a) => focusStep(a, -1))),
  spec("graph.focus_left", "the node to the left", only((a) => focusToward(a, -1, 0))),
  spec("graph.focus_right", "the node to the right", only((a) => focusToward(a, 1, 0))),
  spec("graph.focus_up", "the node above", only((a) => focusToward(a, 0, -1))),
  spec("graph.focus_down", "the node below", only((a) => focusToward(a, 0, 1))),
  spec("graph.unfocus", "leave the node", only(unfocus)),
  spec("graph.open_node", "open the node", openFocused),
  spec("graph.filter", "dim what does not match (a name, or tag:)", (app) => openRow(app, "search")),
];
