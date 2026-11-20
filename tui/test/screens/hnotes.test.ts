import { test } from "bun:test";
import { event, key } from "../kit/drive";
import { hnotePage, THREE, whiteboard } from "../kit/hnotes";
import { snapshotAtBothSizes, snapshotAtBothSizesAsync } from "./snap";

test("a handwritten note with its pages", () => snapshotAtBothSizesAsync("hnotes_pane", [], whiteboard));

test("the list of hnotes", () =>
  snapshotAtBothSizes("list_hnotes", [["A note", ""]], (h) => {
    event(h, { t: "remote", event: { t: "hnotes", answer: { ok: true, data: THREE() } } });
    key(h, "tab");
    const url = "http://127.0.0.1:9/p1";
    event(h, { t: "remote", event: { t: "pages", id: "hn-a", answer: { ok: true, data: [hnotePage("p1", 0, url), hnotePage("p2", 1, null)] } } });
    key(h, "j");
  }));
