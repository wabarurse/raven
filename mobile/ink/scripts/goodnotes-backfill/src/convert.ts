import { mkdir, readdir, readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { z } from "zod";
import { fail, messageOf, ok } from "./result.ts";
import type { Result } from "./result.ts";

const metaSchema = z.object({
  version: z.literal(2),
  notebookId: z.string(),
  title: z.string(),
  package: z.string(),
  pageCount: z.number(),
  coverTone: z.enum(["dark", "light"]),
  createdAt: z.string(),
  editedAt: z.string(),
  stats: z.object({
    strokes: z.number(),
    pictures: z.number(),
    pdfPages: z.number(),
    pdfFiles: z.number(),
    leftOut: z.number(),
  }),
});

export type NotebookStats = z.infer<typeof metaSchema>["stats"];

export type PackageFile = { path: string; bytes: number };
export type PageFile = PackageFile & { id: string; hash: string };
export type AssetFile = PackageFile & { hash: string };

export type Converted = {
  notebookId: string;
  title: string;
  pageCount: number;
  coverTone: "dark" | "light";
  createdAt: string;
  editedAt: string;
  stats: NotebookStats;
  manifest: PackageFile & { hash: string };
  pages: PageFile[];
  assets: AssetFile[];
  bytes: number;
};

export type ConvertRequest = {
  converter: string;
  file: string;
  title: string;
  workDirectory: string;
  strict: boolean;
  onOutput: (text: string) => void;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SHA256 = /^[0-9a-f]{64}$/;

export const sha256 = (data: Uint8Array): string => new Bun.CryptoHasher("sha256").update(data).digest("hex");

const hashOf = async (path: string): Promise<string> => sha256(new Uint8Array(await Bun.file(path).arrayBuffer()));

const sizeOf = async (path: string): Promise<number> => (await stat(path)).size;

const listFiles = async (directory: string): Promise<string[]> => {
  try {
    return (await readdir(directory)).sort();
  } catch {
    return [];
  }
};

const failureLine = (report: string): string => {
  const lines = report.split("\n").map((line) => line.trim()).filter((line) => line.length > 0);
  const failed = lines.find((line) => line.startsWith("FAILED:"));
  if (failed !== undefined) return failed.slice("FAILED:".length).trim();
  return lines.slice(-3).join(" | ");
};

const readPackage = async (directory: string): Promise<Result<Converted>> => {
  const names = await listFiles(directory);
  const metaName = names.find((name) => name.endsWith(".backfill.json"));
  if (metaName === undefined) return fail("the converter wrote no .backfill.json");
  const parsed = metaSchema.safeParse(JSON.parse(await readFile(join(directory, metaName), "utf8")));
  if (!parsed.success) return fail("the converter's .backfill.json is not the version this script reads (2)");
  const meta = parsed.data;
  if (!UUID.test(meta.notebookId)) return fail("the converter wrote no notebook id");
  const packageDirectory = join(directory, meta.package);
  const manifestPath = join(packageDirectory, "manifest.rinkm");
  if (!(await Bun.file(manifestPath).exists())) return fail("the package has no manifest");

  const pages: PageFile[] = [];
  for (const name of await listFiles(join(packageDirectory, "pages"))) {
    const id = name.replace(/\.rinkp$/i, "").toLowerCase();
    if (!name.endsWith(".rinkp") || !UUID.test(id)) continue;
    const path = join(packageDirectory, "pages", name);
    pages.push({ id, hash: await hashOf(path), path, bytes: await sizeOf(path) });
  }
  const assets: AssetFile[] = [];
  for (const name of await listFiles(join(packageDirectory, "assets"))) {
    const hash = name.replace(/\.img$/i, "").toLowerCase();
    if (!name.endsWith(".img") || !SHA256.test(hash)) continue;
    const path = join(packageDirectory, "assets", name);
    assets.push({ hash, path, bytes: await sizeOf(path) });
  }
  const manifest = { path: manifestPath, hash: await hashOf(manifestPath), bytes: await sizeOf(manifestPath) };
  const bytes = manifest.bytes + pages.reduce((sum, file) => sum + file.bytes, 0) + assets.reduce((sum, file) => sum + file.bytes, 0);
  return ok({
    notebookId: meta.notebookId.toLowerCase(),
    title: meta.title,
    pageCount: meta.pageCount,
    coverTone: meta.coverTone,
    createdAt: meta.createdAt,
    editedAt: meta.editedAt,
    stats: meta.stats,
    manifest,
    pages,
    assets,
    bytes,
  });
};

export const convertFile = async (request: ConvertRequest): Promise<Result<Converted>> => {
  try {
    await mkdir(request.workDirectory, { recursive: true });
    const args = [request.converter, request.file, "--out", request.workDirectory, "--overwrite", "--title", request.title];
    if (request.strict) args.push("--strict");
    const process = Bun.spawn(args, { stdout: "pipe", stderr: "pipe" });
    const [out, err, code] = await Promise.all([new Response(process.stdout).text(), new Response(process.stderr).text(), process.exited]);
    const report = `${out}${err}`;
    request.onOutput(report);
    if (code !== 0) return fail(`convert failed: ${failureLine(report)}`);
    return await readPackage(request.workDirectory);
  } catch (error) {
    return fail(`convert failed: ${messageOf(error)}`);
  }
};
