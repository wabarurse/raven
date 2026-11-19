import type { MouseEvent as TuiMouse } from "@opentui/core";
import type { MouseButton, MouseEvent, MouseKind } from "../app/event";

function button(n: number): MouseButton {
  return n === 2 ? "right" : n === 1 ? "middle" : "left";
}

export function toMouseEvent(e: TuiMouse): MouseEvent | null {
  let kind: MouseKind;
  switch (e.type) {
    case "down":
      kind = { t: "down", button: button(e.button) };
      break;
    case "up":
    case "drag-end":
    case "drop":
      kind = { t: "up", button: button(e.button) };
      break;
    case "drag":
      kind = { t: "drag", button: button(e.button) };
      break;
    case "move":
      kind = { t: "moved" };
      break;
    case "scroll": {
      const d = e.scroll?.direction ?? "down";
      kind = d === "up" ? { t: "scrollUp" } : d === "down" ? { t: "scrollDown" } : d === "left" ? { t: "scrollLeft" } : { t: "scrollRight" };
      break;
    }
    default:
      return null;
  }
  return { kind, column: e.x, row: e.y, shift: e.modifiers.shift, alt: e.modifiers.alt, ctrl: e.modifiers.ctrl };
}
