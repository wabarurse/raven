import { matchAppLink, type AppLinkId } from "../app-links";
import { normalize, type NoteIndex } from "../knowledge";
import type { Link, Rgb } from "./inline";
import type { LinkDecor } from "./layout";

export type Follow =
  | { t: "note"; id: string; offset: number | null }
  | { t: "create"; title: string }
  | { t: "external"; url: string }
  | { t: "error"; message: string }
  | { t: "nothing" };

export function appBadge(app: AppLinkId): [string, Rgb] {
  switch (app) {
    case "notion":
      return ["NO", [0x9b, 0x9a, 0x97]];
    case "slack":
      return ["SL", [0xe0, 0x1e, 0x5a]];
    case "linear":
      return ["LI", [0x5e, 0x6a, 0xd2]];
    case "github":
      return ["GH", [0x8b, 0x94, 0x9e]];
  }
}

export function hasScheme(target: string): boolean {
  let letters = 0;
  while (letters < target.length && /[a-z]/.test(target[letters] ?? "")) {
    letters++;
  }
  return letters > 0 && target[letters] === ":";
}

export type Choice = { t: "link"; target: string } | { t: "create"; title: string };

export type Completion = { label: string; detail: string | null; choice: Choice };

export type Completions = { from: number; query: string; options: Completion[] };

export const MAX_OPTIONS = 100;

export class LinkContext {
  readonly index: NoteIndex;
  readonly noteId: string;

  constructor(index: NoteIndex, noteId: string) {
    this.index = index;
    this.noteId = noteId;
  }

  follow(target: string): Follow {
    const r = this.index.resolveTarget(this.noteId, target);
    const note = r.note;
    if (note !== null && r.section !== "" && r.destination === null) {
      return { t: "error", message: `section “${r.section}” was not found in “${note.title}”.` };
    }
    if (note !== null) {
      return { t: "note", id: note.id, offset: r.destination !== null && r.destination > 0 ? r.destination : null };
    }
    if (!r.ambiguous && !hasScheme(target)) {
      const title = (target.split("#")[0] ?? "").trim();
      return title === "" ? { t: "nothing" } : { t: "create", title };
    }
    return { t: "nothing" };
  }

  decor(link: Link): LinkDecor {
    const decor: LinkDecor = { start: link.start, end: link.end, text: [link.text[0], link.text[1]], label: null, badge: null, missing: false };
    if (link.kind === "external") {
      const found = matchAppLink(link.target);
      if (found !== null) {
        decor.badge = appBadge(found.app);
        if (link.text[0] === link.start && link.text[1] === link.end) {
          decor.label = found.label;
        }
      }
      return decor;
    }
    if (link.kind === "embed") {
      return decor;
    }
    if (hasScheme(link.target) && !link.target.startsWith("note:")) {
      return decor;
    }
    const r = this.index.resolveTarget(this.noteId, link.target);
    const section = r.section;
    decor.missing = r.note === null || (section !== "" && r.destination === null);
    if (link.kind === "wiki" && !link.alias && r.note !== null) {
      decor.label = link.target.startsWith("#") ? section : section === "" ? r.note.title : `${r.note.title} › ${section}`;
    }
    return decor;
  }

  completions(query: string): Completion[] {
    const index = this.index;
    const hash = query.indexOf("#");
    const options: Completion[] = [];
    let titles: Map<string, number> | null = null;
    const targetOf = (title: string, id: string): string => {
      if (titles === null) {
        titles = new Map();
        for (const n of index.notes) {
          const k = n.title.toLowerCase();
          titles.set(k, (titles.get(k) ?? 0) + 1);
        }
      }
      return titles.get(title.toLowerCase()) === 1 ? title : `note:${id}`;
    };
    if (hash < 0) {
      const wanted = normalize(query);
      for (let position = 0; position < index.len(); position++) {
        if (options.length >= MAX_OPTIONS) {
          break;
        }
        const note = index.note(position);
        const aliases = index.metadataAt(position).aliases;
        if (![note.title, ...aliases].some((name) => normalize(name).includes(wanted))) {
          continue;
        }
        options.push({ label: note.title, detail: null, choice: { t: "link", target: targetOf(note.title, note.id) } });
      }
      const name = query.trim();
      options.push({ label: name === "" ? "create new note" : `create new note: ${name}`, detail: null, choice: { t: "create", title: name } });
      return options;
    }
    const wantedNote = normalize(query.slice(0, hash));
    const wantedSection = normalize(query.slice(hash + 1));
    for (let position = 0; position < index.len(); position++) {
      const note = index.note(position);
      const metadata = index.metadataAt(position);
      const own = note.id === this.noteId;
      if (wantedNote === "" && !own) {
        continue;
      }
      const target = targetOf(note.title, note.id);
      const named =
        wantedNote === "" ||
        [note.title, target]
          .map((n) => n.split("#")[0] ?? "")
          .concat(metadata.aliases)
          .some((n) => normalize(n) === wantedNote);
      if (!named) {
        continue;
      }
      const headings = metadata.headings.filter((h) => normalize(h.title).includes(wantedSection));
      if (wantedNote !== "") {
        for (const h of headings) {
          options.push({ label: `${note.title}#${h.title}`, detail: `heading ${String(h.level)}`, choice: { t: "link", target: `${target}#${h.title}` } });
        }
        for (const b of metadata.blocks) {
          if (normalize(`^${b.id}`).includes(wantedSection)) {
            options.push({ label: `${note.title}#^${b.id}`, detail: "block", choice: { t: "link", target: `${target}#^${b.id}` } });
          }
        }
      }
      if (own && wantedNote === "") {
        for (const h of headings) {
          options.push({ label: `#${h.title}`, detail: `heading ${String(h.level)}`, choice: { t: "link", target: `#${h.title}` } });
        }
      }
      if (options.length >= MAX_OPTIONS) {
        options.length = MAX_OPTIONS;
        break;
      }
    }
    return options;
  }
}
