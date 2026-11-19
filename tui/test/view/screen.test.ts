import { expect, test } from "bun:test";
import { BOLD, Buffer, indexed, PLAIN, rect, rgb, style } from "../../src/view/buffer";
import { screenStyles, screenText } from "../../src/view/screen";

test("dumps text and only the styled runs", () => {
  const b = new Buffer(rect(0, 0, 10, 2));
  b.setString(1, 0, "日本 ok", PLAIN);
  b.setString(0, 1, "hey", style({ fg: rgb(0xa8, 0x8b, 0xfa), add: BOLD }));
  expect(screenText(b)).toBe(" 日本 ok\nhey\n");
  expect(screenStyles(b, PLAIN)).toBe("  1    0..3    #a88bfa on - bold\n");
});

test("a wide character is one run two cells long", () => {
  const b = new Buffer(rect(0, 0, 6, 1));
  b.setString(0, 0, "a日b", style({ bg: indexed(4) }));
  expect(screenStyles(b, PLAIN)).toBe("  0    0..4    - on i4\n");
});
