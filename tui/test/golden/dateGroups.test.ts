import { expect, test } from "bun:test";
import { z } from "zod";
import { dateBucket, groupByDate, plural } from "../../src/core/dateGroups";
import { zone } from "../kit/zone";
import { expected } from "./load";

const Golden = z.object({
  bucket: z.array(z.object({ tz: z.string(), now: z.number(), iso: z.string(), result: z.object({ key: z.string(), label: z.string(), start: z.number().nullable() }) })),
  group: z.array(
    z.object({
      name: z.string(),
      tz: z.string(),
      now: z.number(),
      rows: z.array(z.object({ id: z.string(), at: z.string() })),
      result: z.array(z.object({ key: z.string(), label: z.string(), items: z.array(z.string()) })),
    }),
  ),
  plural: z.array(z.object({ count: z.number(), noun: z.string(), result: z.string() })),
});

const golden = expected("dateGroups", Golden);

test("buckets match the typescript", () => {
  expect(golden.bucket.length).toBeGreaterThanOrEqual(60);
  for (const c of golden.bucket) {
    expect(dateBucket(c.iso, c.now, zone(c.tz))).toEqual(c.result);
  }
});

test("groups match the typescript", () => {
  expect(golden.group.length).toBeGreaterThanOrEqual(4);
  for (const c of golden.group) {
    const got = groupByDate(c.rows, (r) => r.at, c.now, zone(c.tz)).map((g) => ({ key: g.key, label: g.label, items: g.items.map((r) => r.id) }));
    expect(got).toEqual(c.result);
  }
});

test("plural matches the typescript", () => {
  for (const c of golden.plural) {
    expect(plural(c.count, c.noun)).toBe(c.result);
  }
});
