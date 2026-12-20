import type { Converted } from "./convert.ts";
import type { RemoteNotebook, Snapshot } from "./server.ts";

export type Existence = "new" | "same" | "differs" | "deleted" | "duplicate";

export type Flags = {
  update: boolean;
  overwriteDeviceEdits: boolean;
};

export type Decision =
  | { action: "import"; baseRevision: number }
  | { action: "update"; baseRevision: number }
  | { action: "skip"; reason: string };

export const sameContent = (remote: RemoteNotebook, local: Converted): boolean => {
  if (remote.title !== local.title || remote.pageCount !== local.pageCount || remote.coverTone !== local.coverTone) return false;
  if (remote.manifestHash !== local.manifest.hash) return false;
  if (remote.pages.length !== local.pages.length || remote.assets.length !== local.assets.length) return false;
  const remotePages = new Map(remote.pages.map((page) => [page.id.toLowerCase(), page.hash]));
  if (!local.pages.every((page) => remotePages.get(page.id) === page.hash)) return false;
  const remoteAssets = new Set(remote.assets);
  return local.assets.every((asset) => remoteAssets.has(asset.hash));
};

export const classify = (local: Converted, server: Snapshot, seenInThisRun: ReadonlySet<string>): Existence => {
  if (seenInThisRun.has(local.notebookId)) return "duplicate";
  const remote = server.notebooks.get(local.notebookId);
  if (remote !== undefined) return sameContent(remote, local) ? "same" : "differs";
  return server.deleted.has(local.notebookId) ? "deleted" : "new";
};

export const decide = (existence: Existence, local: Converted, server: Snapshot, flags: Flags): Decision => {
  switch (existence) {
    case "new":
      return { action: "import", baseRevision: 0 };
    case "same":
      return { action: "skip", reason: "already on the server, identical" };
    case "duplicate":
      return { action: "skip", reason: "the same Goodnotes notebook as an earlier file in this run" };
    case "deleted": {
      if (!flags.update) return { action: "skip", reason: "deleted on the server (--update brings it back)" };
      return { action: "update", baseRevision: server.deleted.get(local.notebookId)?.revision ?? 0 };
    }
    case "differs": {
      const remote = server.notebooks.get(local.notebookId);
      if (remote === undefined) return { action: "import", baseRevision: 0 };
      if (!flags.update) return { action: "skip", reason: "already on the server, different (--update replaces it)" };
      if (Date.parse(remote.editedAt) > Date.parse(local.editedAt) && !flags.overwriteDeviceEdits) {
        return { action: "skip", reason: "edited on a device after the Goodnotes file (--overwrite-device-edits replaces it and loses those edits)" };
      }
      return { action: "update", baseRevision: remote.revision };
    }
  }
};
