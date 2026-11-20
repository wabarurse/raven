import type { Raster } from "../core/image/raster";
import type { Result } from "../result";

export const MAX_WIDTH = 4096;

export type Document = {
  pages(): number | null;
  pageSize(page: number): [number, number] | null;
  render(page: number, width: number): Result<Raster, string>;
  close(): void;
};

export type PageRenderer = { name: string; open(pdf: Uint8Array): Result<Document, string> };

export function heightFor(size: [number, number], width: number): number {
  if (size[0] <= 0) {
    return width;
  }
  return Math.max(1, Math.round((size[1] * width) / size[0]));
}

export function onPath(program: string): boolean {
  return Bun.which(program) !== null;
}
