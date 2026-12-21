import type { Converted } from "./convert.ts";
import type { FolderNode } from "./folders.ts";
import { folderKey } from "./paths.ts";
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

export type FolderState = "new" | "exists" | "sibling" | "deleted";

export type ResolvedFolder = {
  node: FolderNode;
  state: FolderState;
  effectiveId: string | null;
  parentId: string | null;
};

export const resolveFolders = (nodes: readonly FolderNode[], server: Snapshot): ResolvedFolder[] => {
  const resolved = new Map<string, ResolvedFolder>();
  const live = [...server.folders.values()];
  for (const node of nodes) {
    const parentId = node.parentKey === null ? null : (resolved.get(node.parentKey)?.effectiveId ?? null);
    const byId = server.folders.get(node.id);
    const sibling = byId === undefined ? live.find((folder) => (folder.parentId?.toLowerCase() ?? null) === parentId && folderKey([folder.name]) === folderKey([node.name])) : undefined;
    let entry: ResolvedFolder;
    if (byId !== undefined) entry = { node, state: "exists", effectiveId: node.id, parentId };
    else if (sibling !== undefined) entry = { node, state: "sibling", effectiveId: sibling.id.toLowerCase(), parentId };
    else if (server.deletedFolders.has(node.id)) entry = { node, state: "deleted", effectiveId: parentId, parentId };
    else entry = { node, state: "new", effectiveId: node.id, parentId };
    resolved.set(node.key, entry);
  }
  return nodes.map((node) => resolved.get(node.key)).filter((entry): entry is ResolvedFolder => entry !== undefined);
};

export const differences = (remote: RemoteNotebook, local: Converted, folderId: string | null): string[] => {
  const found: string[] = [];
  if (remote.title !== local.title) found.push("title");
  if ((remote.folderId?.toLowerCase() ?? null) !== folderId) found.push("folder");
  const sameFiles =
    remote.pageCount === local.pageCount &&
    remote.coverTone === local.coverTone &&
    remote.manifestHash === local.manifest.hash &&
    remote.pages.length === local.pages.length &&
    remote.assets.length === local.assets.length &&
    local.pages.every((page) => remote.pages.some((known) => known.id.toLowerCase() === page.id && known.hash === page.hash)) &&
    local.assets.every((asset) => remote.assets.includes(asset.hash));
  if (!sameFiles) found.push("content");
  return found;
};

export const sameContent = (remote: RemoteNotebook, local: Converted, folderId: string | null): boolean => differences(remote, local, folderId).length === 0;

export const classify = (local: Converted, folderId: string | null, server: Snapshot, seenInThisRun: ReadonlySet<string>): Existence => {
  if (seenInThisRun.has(local.notebookId)) return "duplicate";
  const remote = server.notebooks.get(local.notebookId);
  if (remote !== undefined) return sameContent(remote, local, folderId) ? "same" : "differs";
  return server.deleted.has(local.notebookId) ? "deleted" : "new";
};

export const decide = (existence: Existence, local: Converted, folderId: string | null, server: Snapshot, flags: Flags): Decision => {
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
      if (!flags.update) return { action: "skip", reason: `already on the server, different: ${differences(remote, local, folderId).join(", ")} (--update replaces it)` };
      if (Date.parse(remote.editedAt) > Date.parse(local.editedAt) && !flags.overwriteDeviceEdits) {
        return { action: "skip", reason: "edited on a device after the Goodnotes file (--overwrite-device-edits replaces it and loses those edits)" };
      }
      return { action: "update", baseRevision: remote.revision };
    }
  }
};
