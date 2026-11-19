import { readFileSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";

export const GOLDEN = join(import.meta.dir, "..", "..", "golden");

export function expected<T>(name: string, schema: z.ZodType<T>): T {
  return schema.parse(JSON.parse(readFileSync(join(GOLDEN, "expected", `${name}.json`), "utf8")));
}

export function cases<T>(name: string, schema: z.ZodType<T>): T {
  return schema.parse(JSON.parse(readFileSync(join(GOLDEN, "cases", `${name}.json`), "utf8")));
}
