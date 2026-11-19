import { expect, test } from "bun:test";
import { isoFromMillis, parseIso, UTC } from "../../src/core/time";

test("matches javascript to iso string", () => {
  expect(isoFromMillis(0)).toBe("1970-01-01T00:00:00.000Z");
  expect(isoFromMillis(1_794_535_978_898)).toBe("2026-11-13T02:12:58.898Z");
  expect(isoFromMillis(951_782_400_000)).toBe("2000-02-29T00:00:00.000Z");
  expect(isoFromMillis(1_709_251_199_999)).toBe("2024-02-29T23:59:59.999Z");
  expect(isoFromMillis(-1)).toBe("1969-12-31T23:59:59.999Z");
  expect(isoFromMillis(4_102_444_800_000)).toBe("2100-01-01T00:00:00.000Z");
});

test("iso dates parse like the rust app", () => {
  expect(parseIso("2026-11-13T02:12:58.898Z", UTC)).toBe(1_794_535_978_898);
  expect(parseIso("2026-11-13T03:12:58.898+01:00", UTC)).toBe(1_794_535_978_898);
  expect(parseIso("2026-11-13", UTC)).toBe(Date.UTC(2026, 10, 13));
  expect(parseIso("nope", UTC)).toBeNull();
  expect(parseIso("2026-13-01", UTC)).toBeNull();
});
