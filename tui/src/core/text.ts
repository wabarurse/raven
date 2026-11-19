const JS_SPACE = /^[\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]$/;

export function isJsSpace(c: string): boolean {
  return JS_SPACE.test(c);
}

export function wordCount(text: string): number {
  let n = 0;
  let inWord = false;
  for (const c of text) {
    if (isJsSpace(c)) {
      inWord = false;
    } else if (!inWord) {
      inWord = true;
      n++;
    }
  }
  return n;
}

export function jsTrim(text: string): string {
  return text.replace(/^[\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+|[\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+$/g, "");
}

export function jsTrimStart(text: string): string {
  return text.replace(/^[\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+/, "");
}

export function jsTrimEnd(text: string): string {
  return text.replace(/[\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+$/, "");
}

export function collapseJsSpace(text: string): string {
  let out = "";
  let inSpace = false;
  for (const c of text) {
    if (isJsSpace(c)) {
      if (!inSpace) {
        out += " ";
      }
      inSpace = true;
    } else {
      out += c;
      inSpace = false;
    }
  }
  return out;
}

export function decodeUriComponent(text: string): string | null {
  if (!text.includes("%")) {
    return text;
  }
  try {
    return decodeURIComponent(text);
  } catch {
    return null;
  }
}

export function utf16Len(text: string): number {
  return text.length;
}

export function strWidth(text: string): number {
  return Bun.stringWidth(text);
}

export function charWidth(c: string): number {
  return Bun.stringWidth(c);
}
