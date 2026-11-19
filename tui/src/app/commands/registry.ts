import { CORE_COMMANDS, PAGE_COMMANDS, SHARE_COMMANDS, type CommandSpec } from "./core";
import { LINK_COMMANDS } from "./links";
import { LIST_COMMANDS } from "./list";

export type Slot = "graph" | "attach" | "hnotes";

const slots: Record<Slot, CommandSpec[]> = { graph: [], attach: [], hnotes: [] };

export function registerCommands(slot: Slot, specs: readonly CommandSpec[]): void {
  slots[slot] = [...specs];
}

export function allCommands(): CommandSpec[] {
  return [...CORE_COMMANDS.slice(0, 2), ...LIST_COMMANDS, ...CORE_COMMANDS.slice(2), ...PAGE_COMMANDS, ...slots.graph, ...LINK_COMMANDS, ...slots.attach, ...SHARE_COMMANDS, ...slots.hnotes];
}

export function findCommand(id: string): CommandSpec | null {
  return allCommands().find((c) => c.id === id) ?? null;
}
