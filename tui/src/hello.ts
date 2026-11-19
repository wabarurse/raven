import { createElement } from "react";
import { createCliRenderer } from "@opentui/core";
import { createRoot } from "@opentui/react";

export function Hello(props: { name: string }) {
  return createElement("box", { flexDirection: "column" }, createElement("text", { fg: "#a88bfa" }, `hello ${props.name}`));
}

export async function run(): Promise<void> {
  const renderer = await createCliRenderer({ exitOnCtrlC: true });
  createRoot(renderer).render(createElement(Hello, { name: "raven" }));
}
