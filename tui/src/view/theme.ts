import { BOLD, Buffer, indexed, RESET, rgb, rgbOf, isIndexed, style, type Color, type Style } from "./buffer";

type Rgb = [number, number, number];

export const HEADINGS_DARK: Rgb[] = [
  [0xa8, 0x8b, 0xfa],
  [0xbf, 0xa6, 0xfd],
  [0xd4, 0xc2, 0xff],
];
export const HEADINGS_LIGHT: Rgb[] = [
  [0x6d, 0x28, 0xd9],
  [0x7c, 0x3a, 0xed],
  [0x9d, 0x74, 0xf7],
];

export const TOKENS: Rgb[] = [
  [0x1e, 0x1e, 0x1e],
  [0x26, 0x26, 0x26],
  [0x33, 0x33, 0x33],
  [0xda, 0xda, 0xda],
  [0x99, 0x99, 0x99],
  [0x30, 0x30, 0x30],
  [0xa8, 0x8b, 0xfa],
  [0xdc, 0x26, 0x26],
  [0x47, 0x3f, 0x60],
  [0xcc, 0xcc, 0xcc],
  [0x4a, 0x40, 0x1f],
  [0x3b, 0x4c, 0x6d],
];

export function lightBackground(colorfgbg: string | null): boolean {
  if (colorfgbg === null) {
    return false;
  }
  const last = colorfgbg.split(";").pop() ?? "";
  const t = last.trim();
  if (!/^\+?\d+$/.test(t)) {
    return false;
  }
  const bg = parseInt(t, 10);
  if (bg > 255) {
    return false;
  }
  return bg === 7 || (bg >= 9 && bg !== 8 && bg <= 15);
}

const STEPS = [0, 95, 135, 175, 215, 255];

export function nearest256([r, g, b]: Rgb): number {
  const distance = ([x, y, z]: Rgb): number => (r - x) ** 2 + (g - y) ** 2 + (b - z) ** 2;
  const step = (v: number): number => {
    let best = 0;
    for (let i = 1; i < 6; i++) {
      if (Math.abs((STEPS[i] ?? 0) - v) < Math.abs((STEPS[best] ?? 0) - v)) {
        best = i;
      }
    }
    return best;
  };
  const ri = step(r);
  const gi = step(g);
  const bi = step(b);
  const cubeRgb: Rgb = [STEPS[ri] ?? 0, STEPS[gi] ?? 0, STEPS[bi] ?? 0];
  const cubeIndex = 16 + 36 * ri + 6 * gi + bi;
  let grey = 0;
  for (let i = 1; i < 24; i++) {
    const v = 8 + 10 * i;
    const w = 8 + 10 * grey;
    if (distance([v, v, v]) < distance([w, w, w])) {
      grey = i;
    }
  }
  const gv = 8 + 10 * grey;
  return distance([gv, gv, gv]) < distance(cubeRgb) ? 232 + grey : cubeIndex;
}

export class Theme {
  bg: Color = RESET;
  panel: Color = RESET;
  hover: Color;
  text: Color;
  muted: Color;
  border: Color;
  accent: Color;
  danger: Color;
  selection: Color;
  code: Color;
  highlight: Color;
  find: Color;
  headings: Color[];
  readonly truecolor: boolean;

  private constructor(truecolor: boolean) {
    this.truecolor = truecolor;
    const c = (t: Rgb | undefined): Color => this.rgb(t ?? [0, 0, 0]);
    this.hover = c(TOKENS[2]);
    this.text = c(TOKENS[3]);
    this.muted = c(TOKENS[4]);
    this.border = c(TOKENS[5]);
    this.accent = c(TOKENS[6]);
    this.danger = c(TOKENS[7]);
    this.selection = c(TOKENS[8]);
    this.code = c(TOKENS[9]);
    this.highlight = c(TOKENS[10]);
    this.find = c(TOKENS[11]);
    this.headings = HEADINGS_DARK.map((h) => this.rgb(h));
  }

  static truecolor(): Theme {
    return new Theme(true);
  }

  static indexed(): Theme {
    return new Theme(false);
  }

  static detect(colorterm: string | null): Theme {
    return colorterm !== null && (colorterm.includes("truecolor") || colorterm.includes("24bit")) ? Theme.truecolor() : Theme.indexed();
  }

  onLightBackground(): Theme {
    this.headings = HEADINGS_LIGHT.map((h) => this.rgb(h));
    return this;
  }

  rgb([r, g, b]: Rgb): Color {
    return this.truecolor ? rgb(r, g, b) : indexed(nearest256([r, g, b]));
  }

  isTruecolor(): boolean {
    return this.truecolor;
  }

  fit(buffer: Buffer): void {
    if (this.truecolor) {
      return;
    }
    const f = (c: Color): Color => (c >= 0 ? indexed(nearest256(rgbOf(c))) : c);
    for (const cell of buffer.content) {
      cell.fg = f(cell.fg);
      cell.bg = f(cell.bg);
      cell.underline = f(cell.underline);
    }
  }

  base(): Style {
    return style({ fg: this.text, bg: this.bg });
  }

  mutedStyle(): Style {
    return style({ fg: this.muted, bg: this.bg });
  }

  panelStyle(): Style {
    return style({ fg: this.text, bg: this.panel });
  }

  title(): Style {
    return style({ fg: this.text, bg: this.bg, add: BOLD });
  }

  equals(o: Theme): boolean {
    return JSON.stringify(this) === JSON.stringify(o);
  }
}

export { isIndexed };
