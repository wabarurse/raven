import { expect, test } from "bun:test";
import { createElement } from "react";
import { testRender } from "@opentui/react/test-utils";
import { Hello } from "../src/hello";

test("renders", async () => {
  const setup = await testRender(createElement(Hello, { name: "raven" }), { width: 20, height: 3 });
  await setup.renderOnce();
  expect(setup.captureCharFrame()).toContain("hello raven");
  setup.renderer.destroy();
});
