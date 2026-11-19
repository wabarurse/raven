import { CORE_COMMANDS, PAGE_COMMANDS, SHARE_COMMANDS, type CommandSpec } from "./core";
import { LINK_COMMANDS } from "./links";
import { LIST_COMMANDS } from "./list";

const extra: CommandSpec[] = [];

export function registerCommands(specs: readonly CommandSpec[]): void {
  for (const s of specs) {
    if (!extra.some((e) => e.id === s.id)) {
      extra.push(s);
    }
  }
}

export function allCommands(): CommandSpec[] {
  return [...CORE_COMMANDS.slice(0, 2), ...LIST_COMMANDS, ...CORE_COMMANDS.slice(2), ...PAGE_COMMANDS, ...LINK_COMMANDS, ...SHARE_COMMANDS, ...extra];
}

export function findCommand(id: string): CommandSpec | null {
  return allCommands().find((c) => c.id === id) ?? null;
}
