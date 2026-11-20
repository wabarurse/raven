import type { Note } from "../../src/core/knowledge";

export const NOTES = 5000;
export const WORDS = ["raven", "note", "graph", "link", "editor", "table", "search", "index", "terminal", "frame", "cursor", "margin", "letter", "kitchen", "garden", "window", "morning", "evening", "river", "mountain", "library", "project", "meeting", "budget", "review", "release", "ticket", "branch", "merge", "deploy", "server", "client", "sync", "offline", "local", "remote", "draft", "outline", "heading", "section", "paragraph", "quote", "list", "task", "done", "todo", "idea", "question", "answer", "reason", "example", "result", "figure", "number", "average", "median", "worst", "better", "faster", "slower", "simple", "plain", "quiet", "bright", "yellow", "purple", "Zürich", "café", "naïve", "日本語", "über", "straße"];

const MASK = (1n << 64n) - 1n;

class Random {
  constructor(private state: bigint) {}

  next(): number {
    this.state = (this.state + 0x9e3779b97f4a7c15n) & MASK;
    let z = this.state;
    z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK;
    return Number((z ^ (z >> 31n)) >> 16n);
  }

  below(bound: number): number {
    return this.next() % bound;
  }

  word(): string {
    return WORDS[this.below(WORDS.length)] ?? "";
  }

  sentence(words: number): string {
    return Array.from({ length: words }, () => this.word()).join(" ");
  }
}

const pad = (n: number, w: number): string => String(n).padStart(w, "0");
export const titleOf = (n: number): string => `${WORDS[n % WORDS.length] ?? ""} ${WORDS[Math.floor(n / WORDS.length) % WORDS.length] ?? ""} ${pad(n, 4)}`;
const idOf = (n: number): string => `00000000-0000-4000-8000-${pad(n, 12)}`;

function bodyOf(n: number, r: Random): string {
  let text = "";
  if (n % 7 === 0) {
    text += `---\naliases: [alias ${n}, "second ${n}"]\ntags: [${r.word()}, area]\n---\n`;
  }
  const sections = 2 + r.below(4);
  for (let section = 0; section < sections; section++) {
    text += `## ${r.sentence(2)} ${section}\n\n`;
    const paragraphs = 1 + r.below(3);
    for (let paragraph = 0; paragraph < paragraphs; paragraph++) {
      text += r.sentence(12 + r.below(30));
      const other = r.below(NOTES);
      const kind = r.below(8);
      text +=
        kind === 0 ? ` [[${titleOf(other)}#${WORDS[0] ?? ""} 0]]`
        : kind === 1 ? ` [[${titleOf(other).toUpperCase()}|shown as]]`
        : kind === 2 ? ` [[note:${idOf(other)}]]`
        : kind === 3 ? ` ![[${titleOf(other)}]]`
        : kind === 4 ? ` [[alias ${other - (other % 7)}]]`
        : kind === 5 ? " [[a note nobody wrote]]"
        : kind === 6 ? ` [[${titleOf(other)}#^block-${other}]]`
        : ` [[${titleOf(other)}]]`;
      text += ` #${r.word()} and ${r.sentence(4)}.`;
      if (paragraph === 0 && section === 0) {
        text += ` ^block-${n}`;
      }
      text += "\n\n";
    }
    if (section % 2 === 1) {
      text += `- [ ] ${r.sentence(5)}\n- [x] ${r.sentence(4)}\n\n\`\`\`rust\nlet text = "[[not a link]] #${r.word()}";\n\`\`\`\n\n`;
    }
  }
  return text;
}

export function generatedNotes(): Note[] {
  const r = new Random(20_261_113n);
  return Array.from({ length: NOTES }, (_, n): Note => ({ id: idOf(n), title: titleOf(n), content: bodyOf(n, r), isBookmarked: false, isPublic: false, createdAt: "2026-11-13T00:00:00.000Z", updatedAt: "2026-11-13T00:00:00.000Z" }));
}

export function longNote(lines: number): string {
  let text = "";
  for (let n = 0; n < lines; n++) {
    const k = n % 12;
    text +=
      k === 0 ? `## section ${n}`
      : k === 1 || k === 7 ? ""
      : k <= 4 ? `Line ${n} is prose with a [[wiki link]] and **bold** words, long enough to wrap at most widths because that is what the wrap cache has to cope with — 日本語 too.`
      : k <= 6 ? `- [ ] item ${n} with \`code\``
      : k === 8 ? "\`\`\`rust"
      : k === 9 ? `let x${n} = ${n};`
      : k === 10 ? "\`\`\`"
      : `short line ${n}`;
    text += "\n";
  }
  return text;
}

export class Timings {
  readonly samples: number[];

  constructor(samples: number[]) {
    this.samples = [...samples].sort((a, b) => a - b);
  }

  average(): number {
    return this.samples.reduce((a, b) => a + b, 0) / Math.max(1, this.samples.length);
  }

  percentile(p: number): number {
    const at = Math.min(Math.max(Math.ceil(this.samples.length * p), 1), this.samples.length) - 1;
    return this.samples[at] ?? 0;
  }

  median(): number {
    return this.percentile(0.5);
  }

  worst(): number {
    return this.samples.at(-1) ?? 0;
  }
}

export const PERF = process.env.RAVEN_TUI_PERF === "1";
export const f3 = (n: number): string => n.toFixed(3);
