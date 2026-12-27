import { folderId, folderKey, folderNameProblem, folderSegments } from "./paths.ts";
import type { FolderPath } from "./paths.ts";
import { fail, ok } from "./result.ts";
import type { Result } from "./result.ts";

export type FolderNode = {
  key: string;
  id: string;
  name: string;
  path: string[];
  parentKey: string | null;
  depth: number;
  notebooks: number;
  fromMeta: boolean;
};

const prefixesOf = (path: FolderPath): string[][] => path.map((_, index) => path.slice(0, index + 1));

export const buildFolderTree = (notebookFolders: readonly FolderPath[], metaFolders: readonly FolderPath[]): Result<FolderNode[]> => {
  const nodes = new Map<string, FolderNode>();
  const touch = (path: FolderPath, fromMeta: boolean): FolderNode | null => {
    const key = folderKey(path);
    const known = nodes.get(key);
    if (known !== undefined) return known;
    const name = path[path.length - 1];
    if (name === undefined) return null;
    const node: FolderNode = {
      key,
      id: folderId(path),
      name,
      path: [...path],
      parentKey: path.length > 1 ? folderKey(path.slice(0, -1)) : null,
      depth: path.length,
      notebooks: 0,
      fromMeta,
    };
    nodes.set(key, node);
    return node;
  };
  for (const folders of notebookFolders) {
    const path = folderSegments(folders);
    for (const prefix of prefixesOf(path)) touch(prefix, false);
    const own = nodes.get(folderKey(path));
    if (own !== undefined) own.notebooks += 1;
  }
  for (const folders of metaFolders) {
    for (const prefix of prefixesOf(folderSegments(folders))) touch(prefix, true);
  }
  for (const node of nodes.values()) {
    const problem = folderNameProblem(node.name);
    if (problem !== null) return fail(`the folder "${node.path.join(" / ")}" cannot be created: ${problem}`);
  }
  const byKey = (a: FolderNode, b: FolderNode): number => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
  const ordered = [...nodes.values()].sort((a, b) => (a.depth !== b.depth ? a.depth - b.depth : byKey(a, b)));
  return ok(ordered);
};
