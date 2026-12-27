import { readdir, readFile, stat } from "node:fs/promises";
import { basename, dirname, join, relative, resolve, sep } from "node:path";
import { z } from "zod";
import { fail, messageOf, ok } from "./result.ts";
import type { Result } from "./result.ts";
import { folderSegments, notebookTitle } from "./paths.ts";

export const META_FILE = ".goodnotesmeta";
export const SOURCE_EXTENSION = ".goodnotes";

export type Source = {
  file: string;
  relative: string;
  folders: string[];
  name: string;
  title: string;
  bytes: number;
};

export type Discovery = {
  input: string;
  base: string;
  metaFile: string | null;
  metaFolders: string[][];
  sources: Source[];
};

const metaSchema = z.object({ items: z.array(z.object({ path: z.string() })) });

const byPath = (a: string, b: string): number => {
  const natural = a.localeCompare(b, "en", { numeric: true, sensitivity: "base" });
  if (natural !== 0) return natural;
  return a < b ? -1 : a > b ? 1 : 0;
};

const exists = async (path: string): Promise<boolean> => {
  try {
    await stat(path);
    return true;
  } catch {
    return false;
  }
};

const findMeta = async (start: string): Promise<string | null> => {
  let directory = start;
  for (;;) {
    const candidate = join(directory, META_FILE);
    if (await exists(candidate)) return candidate;
    const parent = dirname(directory);
    if (parent === directory) return null;
    directory = parent;
  }
};

const readMeta = async (path: string): Promise<Result<string[]>> => {
  try {
    const parsed = metaSchema.safeParse(JSON.parse(await readFile(path, "utf8")));
    if (!parsed.success) return fail(`${path} is not a Goodnotes folder list`);
    return ok(parsed.data.items.map((item) => item.path));
  } catch (error) {
    return fail(`cannot read ${path}: ${messageOf(error)}`);
  }
};

const inScope = (path: readonly string[], scope: readonly string[]): boolean => {
  const shared = Math.min(path.length, scope.length);
  for (let index = 0; index < shared; index++) if (path[index]?.toLowerCase() !== scope[index]?.toLowerCase()) return false;
  return path.length > 0;
};

const walk = async (directory: string): Promise<string[]> => {
  const entries = await readdir(directory, { withFileTypes: true });
  const found: string[] = [];
  for (const entry of entries) {
    if (entry.name.startsWith(".")) continue;
    const path = join(directory, entry.name);
    if (entry.isDirectory()) found.push(...(await walk(path)));
    else if (entry.isFile() && entry.name.toLowerCase().endsWith(SOURCE_EXTENSION)) found.push(path);
  }
  return found.sort(byPath);
};

const sourceOf = async (file: string, base: string): Promise<Source> => {
  const parts = relative(base, file).split(sep);
  const fileName = parts.pop() ?? basename(file);
  const folders = parts;
  const name = fileName.slice(0, fileName.length - SOURCE_EXTENSION.length);
  const info = await stat(file);
  return {
    file,
    relative: relative(base, file),
    folders: folderSegments(folders),
    name,
    title: notebookTitle(name),
    bytes: info.size,
  };
};

export const discover = async (inputPath: string): Promise<Result<Discovery>> => {
  const input = resolve(inputPath);
  let info;
  try {
    info = await stat(input);
  } catch {
    return fail(`${input} does not exist`);
  }
  if (info.isFile()) {
    if (!input.toLowerCase().endsWith(SOURCE_EXTENSION)) return fail(`${input} is not a ${SOURCE_EXTENSION} file`);
    const base = dirname(input);
    return ok({ input, base, metaFile: null, metaFolders: [], sources: [await sourceOf(input, base)] });
  }
  const metaFile = await findMeta(input);
  let metaFolders: string[][] = [];
  const base = metaFile !== null ? dirname(metaFile) : dirname(input);
  if (metaFile !== null) {
    const meta = await readMeta(metaFile);
    if (!meta.ok) return meta;
    const scope = folderSegments(relative(base, input).split(sep));
    metaFolders = meta.data.map((path) => folderSegments(path.split("/"))).filter((path) => inScope(path, scope));
  }
  const files = await walk(input);
  const sources = await Promise.all(files.map((file) => sourceOf(file, base)));
  return ok({ input, base, metaFile, metaFolders, sources });
};
