import { test } from "bun:test";
import { bar, REFINED } from "../../src/app/screens/strip";
import { advance, ex, key, open, vim } from "../kit/drive";
import { FakeOpenAi } from "../kit/fakeOpenai";
import { set } from "../kit/graph";
import { connect, connectRefine, net, refineUntil, type Harness } from "../kit/harness";
import { NOTES } from "./notes";
import { snapshotAtBothSizesAsync } from "./snap";

const REPLY = "## Standup\n\n- Yesterday: the key map.\n- Today: the store thread.\n";

async function snap(name: string, openai: FakeOpenAi, withKey: boolean, arrange: (h: Harness) => Promise<void>): Promise<void> {
  try {
    await snapshotAtBothSizesAsync(name, NOTES, async (h) => {
      if (withKey) {
        set(h, "openai_api_key", "sk-proj-scripted");
      }
      connectRefine(h, openai.url());
      connect(h, { apiUrl: "http://127.0.0.1:9" });
      await net(h);
      await arrange(h);
    });
  } finally {
    openai.stop();
  }
}

function barText(h: Harness): string {
  const o = h.app.note;
  if (o === null) {
    return "";
  }
  const b = bar(h.app, o);
  return b === null ? "" : b.text;
}

test("a refine at work shimmers over the note", () => {
  const openai = FakeOpenAi.start();
  openai.hold();
  return snap("refine__refine_working", openai, true, async (h) => {
    open(h, "standup");
    vim(h, "R");
    await refineUntil(h, "the key check", (x) => barText(x) === "checking your api key\u2026");
    advance(h, 700);
  });
});

test("a refine of the highlighted lines shimmers over them only", () => {
  const openai = FakeOpenAi.start();
  openai.hold();
  return snap("refine__refine_selection", openai, true, async (h) => {
    open(h, "reading list");
    key(h, "down");
    key(h, "down");
    vim(h, "vl");
    vim(h, "R");
    await refineUntil(h, "the key check", (x) => barText(x) === "checking your api key\u2026");
    advance(h, 700);
  });
});

test("a refine that landed shows the refined bar", () => {
  const openai = FakeOpenAi.start();
  openai.reply(REPLY);
  openai.reply(REPLY);
  return snap("refine__refine_applied", openai, true, async (h) => {
    open(h, "standup");
    vim(h, "R");
    await refineUntil(h, "the refine to land", (x) => barText(x).startsWith(REFINED));
  });
});

test("a refine without a key shows the error bar", () =>
  snap("refine__refine_error", FakeOpenAi.start(), false, async (h) => {
    open(h, "standup");
    vim(h, "R");
    await refineUntil(h, "the refusal", (x) => barText(x).startsWith("add openai_api_key"));
  }));

test("the export path prompt", () =>
  snap("refine__export_prompt", FakeOpenAi.start(), false, async (h) => {
    open(h, "reading list");
    ex(h, "export");
    await Promise.resolve();
  }));
