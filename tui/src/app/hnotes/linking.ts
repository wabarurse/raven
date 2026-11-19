import { compareByDegree, entityDegrees } from "../../../../shared/graph/src/degree";
import { hnoteLabel, linkOther, type Link } from "../../net/remote";
import type { App } from "../app";
import type { Command } from "../event";
import { top } from "../shell/pages";
import * as toast from "../shell/toast";

export type Entity = { type: string; id: string; label: string };

export const NO_LINKS = "no links yet: :link <name> links this handwritten note to a note";

export function hnoteOnTop(app: App): string | null {
  const page = top(app);
  return page.t === "hnote" ? page.id : null;
}

function everything(app: App): Entity[] {
  return [
    ...app.notes.map((n): Entity => ({ type: "note", id: n.id, label: n.title })),
    ...app.hnotes.listed().map((h): Entity => ({ type: "hnote", id: h.id, label: hnoteLabel(h) })),
  ];
}

export function linksOf(app: App, id: string): Link[] {
  return (app.links.all ?? []).filter((l) => (l.entityAType === "hnote" && l.entityAId === id) || (l.entityBType === "hnote" && l.entityBId === id));
}

export function linked(app: App, id: string): Entity[] {
  const all = everything(app);
  return linksOf(app, id).flatMap((l) => {
    const [type, other] = linkOther(l, id);
    const found = all.find((e) => e.type === type && e.id === other);
    return found === undefined ? [] : [found];
  });
}

export function candidates(app: App, id: string): Entity[] {
  const taken = new Set(linked(app, id).map((e) => `${e.type}:${e.id}`));
  const degrees = entityDegrees(app.links.all ?? []);
  return everything(app)
    .filter((e) => !(e.type === "hnote" && e.id === id) && !taken.has(`${e.type}:${e.id}`))
    .sort((a, b) => compareByDegree(degrees, a, b));
}

function named(options: Entity[], name: string): Entity | null {
  const lower = name.trim().toLowerCase();
  return options.find((e) => e.label.toLowerCase() === lower) ?? options.find((e) => e.label.toLowerCase().startsWith(lower)) ?? null;
}

export function link(app: App, id: string, name: string): Command[] {
  if (name.trim() === "") {
    const now = linked(app, id);
    app.notice = now.length === 0 ? NO_LINKS : `linked: ${now.map((e) => e.label).join(", ")}`;
    return [];
  }
  const target = named(candidates(app, id), name);
  if (target === null) {
    toast.error(app, `nothing to link called “${name.trim()}”`);
    return [];
  }
  return [{ t: "remote", request: { t: "createLink", body: { entity_a_type: "hnote", entity_a_id: id, entity_b_type: target.type, entity_b_id: target.id } } }];
}

export function unlink(app: App, id: string, name: string): Command[] {
  const target = named(linked(app, id), name);
  const found = target === null ? undefined : linksOf(app, id).find((l) => linkOther(l, id)[1] === target.id);
  if (found === undefined) {
    toast.error(app, `not linked: “${name.trim()}”`);
    return [];
  }
  return [{ t: "remote", request: { t: "deleteLink", id: found.id } }];
}
