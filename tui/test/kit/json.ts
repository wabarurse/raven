import { z } from "zod";

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
export type JsonObject = { [key: string]: Json };

const JsonSchema: z.ZodType<Json> = z.lazy(() => z.union([z.null(), z.boolean(), z.number(), z.string(), z.array(JsonSchema), z.record(z.string(), JsonSchema)]));

export function parseJson(text: string): Json {
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    return null;
  }
  const r = JsonSchema.safeParse(raw);
  return r.success ? r.data : null;
}

export function toJson(value: unknown): Json {
  return parseJson(JSON.stringify(value));
}

export function isObject(v: Json | undefined): v is JsonObject {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

export function field(v: Json | undefined, key: string): Json | undefined {
  return isObject(v) ? v[key] : undefined;
}

export function str(v: Json | undefined, key: string): string {
  const f = field(v, key);
  return typeof f === "string" ? f : "";
}

export function optStr(v: Json | undefined, key: string): string | null {
  const f = field(v, key);
  return typeof f === "string" ? f : null;
}

export function bool(v: Json | undefined, key: string): boolean {
  return field(v, key) === true;
}

export function num(v: Json | undefined, key: string): number {
  const f = field(v, key);
  return typeof f === "number" ? f : 0;
}

export function arr(v: Json | undefined, key: string): Json[] {
  const f = field(v, key);
  return Array.isArray(f) ? f : [];
}
