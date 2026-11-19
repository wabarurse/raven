import { registerCommands } from "../commands/registry";
import type { AttachHooks } from "../attach/hooks";
import type { Command } from "../event";
import { GRAPH } from "../screens/ids";
import { registerScreens } from "../screens/registry";
import { GRAPH_COMMANDS } from "./commands";
import { afterUpdate, configure, onEvent, setFilter } from "./flow";
import type { GraphEvent } from "./model";
import { hints, hover, mouse, render, statusLeft } from "./screen";

const none = (): Command[] => [];

export function graphHooks(base: AttachHooks): AttachHooks {
  return {
    ...base,
    graphStatusLeft: statusLeft,
    graphHints: hints,
    graphAfterUpdate: afterUpdate,
    graphHover: hover,
    graphFilter: setFilter,
    hnotesChanged: (app) => {
      base.hnotesChanged(app);
      app.graph.dirty = true;
    },
    linksChanged: (app) => {
      base.linksChanged(app);
      app.graph.dirty = true;
    },
    extraEvent: (app, event) => {
      if (event.t !== "graph") {
        return base.extraEvent(app, event);
      }
      if (!onEvent(app, event.event)) {
        app.nothingChanged();
      }
      return [];
    },
    applySettings: (app, settings, images, commands) => {
      base.applySettings(app, settings, images, commands);
      configure(app, settings.graph);
      afterUpdate(app, commands);
    },
  };
}

let installed = false;

export function installGraph(): void {
  if (installed) {
    return;
  }
  installed = true;
  registerCommands("graph", GRAPH_COMMANDS);
  registerScreens([{ id: GRAPH, context: "graph", render, mouse, text: none }]);
}

export type { GraphEvent };
