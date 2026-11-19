import type { ScreenId } from "../screens/ids";
import { NOTE } from "../screens/ids";

export class AttachState {
  textSizing = false;
  quickLookOpen = false;
  viewer: { name: string; anchor: unknown } | null = null;
  dialog: unknown = null;
  dialogReturn: ScreenId = NOTE;
  attachDir = "~/";
  saveDir = "~";
  tmux = false;
  enterOnAttachment = "auto";
}
