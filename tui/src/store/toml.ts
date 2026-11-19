export type TomlValue =
  | { t: "string"; value: string }
  | { t: "integer"; value: number }
  | { t: "float"; value: number }
  | { t: "bool"; value: boolean }
  | { t: "array"; items: TomlValue[] }
  | { t: "datetime"; value: string }
  | { t: "inline"; table: TomlTable };

export type TomlEntry = { key: string; line: number; keyLine: number; value: TomlValue | null; table: TomlTable | null };

export type TomlTable = { entries: TomlEntry[]; line: number };

export type TomlError = { line: number; message: string };

export type TomlParse = { ok: true; data: TomlTable } | { ok: false; error: TomlError };

class Fail {
  readonly error: TomlError;

  constructor(error: TomlError) {
    this.error = error;
  }
}

class Lexer {
  readonly s: string;
  i = 0;

  constructor(s: string) {
    this.s = s;
  }

  line(at = this.i): number {
    let n = 1;
    for (let k = 0; k < at && k < this.s.length; k++) {
      if (this.s[k] === "\n") {
        n++;
      }
    }
    return n;
  }

  fail(message: string, at = this.i): Fail {
    return new Fail({ line: this.line(at), message });
  }

  ch(): string | undefined {
    return this.s[this.i];
  }

  ws(): void {
    while (this.ch() === " " || this.ch() === "\t") {
      this.i++;
    }
  }

  comment(): void {
    if (this.ch() === "#") {
      while (this.ch() !== undefined && this.ch() !== "\n") {
        this.i++;
      }
    }
  }

  eol(): void {
    this.ws();
    this.comment();
    if (this.ch() === "\r" && this.s[this.i + 1] === "\n") {
      this.i += 2;
      return;
    }
    if (this.ch() === "\n") {
      this.i++;
      return;
    }
    if (this.ch() !== undefined) {
      throw this.fail(`invalid key-value pair\nexpected newline, \`#\``);
    }
  }

  key(): string[] {
    const parts: string[] = [];
    for (;;) {
      this.ws();
      const c = this.ch();
      if (c === '"') {
        parts.push(this.basic());
      } else if (c === "'") {
        parts.push(this.literal());
      } else {
        const start = this.i;
        while (/[A-Za-z0-9_-]/.test(this.ch() ?? "\n")) {
          this.i++;
        }
        if (this.i === start) {
          throw this.fail("invalid key");
        }
        parts.push(this.s.slice(start, this.i));
      }
      this.ws();
      if (this.ch() === ".") {
        this.i++;
        continue;
      }
      return parts;
    }
  }

  basic(): string {
    if (this.s.startsWith('"""', this.i)) {
      this.i += 3;
      if (this.ch() === "\n") {
        this.i++;
      }
      let out = "";
      for (;;) {
        if (this.ch() === undefined) {
          throw this.fail("invalid multiline basic string");
        }
        if (this.s.startsWith('"""', this.i)) {
          this.i += 3;
          return out;
        }
        if (this.ch() === "\\") {
          out += this.escape();
          continue;
        }
        out += this.ch();
        this.i++;
      }
    }
    const start = this.i;
    this.i++;
    let out = "";
    for (;;) {
      const c = this.ch();
      if (c === undefined || c === "\n") {
        throw this.fail("invalid basic string", start);
      }
      if (c === '"') {
        this.i++;
        return out;
      }
      if (c === "\\") {
        out += this.escape();
        continue;
      }
      out += c;
      this.i++;
    }
  }

  escape(): string {
    this.i++;
    const c = this.ch();
    this.i++;
    switch (c) {
      case "b":
        return "\b";
      case "t":
        return "\t";
      case "n":
        return "\n";
      case "f":
        return "\f";
      case "r":
        return "\r";
      case '"':
        return '"';
      case "\\":
        return "\\";
      case "u":
      case "U": {
        const len = c === "u" ? 4 : 8;
        const hex = this.s.slice(this.i, this.i + len);
        if (!/^[0-9a-fA-F]+$/.test(hex) || hex.length !== len) {
          throw this.fail("invalid unicode escape");
        }
        this.i += len;
        return String.fromCodePoint(parseInt(hex, 16));
      }
      default:
        throw this.fail("invalid escape sequence");
    }
  }

  literal(): string {
    if (this.s.startsWith("'''", this.i)) {
      this.i += 3;
      if (this.ch() === "\n") {
        this.i++;
      }
      const end = this.s.indexOf("'''", this.i);
      if (end < 0) {
        throw this.fail("invalid multiline literal string");
      }
      const out = this.s.slice(this.i, end);
      this.i = end + 3;
      return out;
    }
    const start = this.i;
    this.i++;
    const end = this.s.indexOf("'", this.i);
    const nl = this.s.indexOf("\n", this.i);
    if (end < 0 || (nl >= 0 && nl < end)) {
      throw this.fail("invalid literal string", start);
    }
    const out = this.s.slice(this.i, end);
    this.i = end + 1;
    return out;
  }

  value(): TomlValue {
    this.ws();
    const c = this.ch();
    if (c === '"') {
      return { t: "string", value: this.basic() };
    }
    if (c === "'") {
      return { t: "string", value: this.literal() };
    }
    if (c === "[") {
      this.i++;
      const items: TomlValue[] = [];
      for (;;) {
        this.skipBlank();
        if (this.ch() === "]") {
          this.i++;
          return { t: "array", items };
        }
        items.push(this.value());
        this.skipBlank();
        if (this.ch() === ",") {
          this.i++;
          continue;
        }
        if (this.ch() === "]") {
          this.i++;
          return { t: "array", items };
        }
        throw this.fail("invalid array\nexpected `]`");
      }
    }
    if (c === "{") {
      this.i++;
      const table: TomlTable = { entries: [], line: this.line() };
      this.ws();
      if (this.ch() === "}") {
        this.i++;
        return { t: "inline", table };
      }
      for (;;) {
        const keyLine = this.line();
        const key = this.key();
        if (this.ch() !== "=") {
          throw this.fail("invalid inline table\nexpected `=`");
        }
        this.i++;
        const v = this.value();
        insert(table, key, { key: key[key.length - 1] ?? "", line: keyLine, keyLine, value: v, table: null }, this);
        this.ws();
        if (this.ch() === ",") {
          this.i++;
          continue;
        }
        if (this.ch() === "}") {
          this.i++;
          return { t: "inline", table };
        }
        throw this.fail("invalid inline table\nexpected `}`");
      }
    }
    const start = this.i;
    while (/[A-Za-z0-9_+\-.:]/.test(this.ch() ?? "\n")) {
      this.i++;
    }
    const word = this.s.slice(start, this.i);
    if (word === "true") {
      return { t: "bool", value: true };
    }
    if (word === "false") {
      return { t: "bool", value: false };
    }
    if (/^[+-]?(0|[1-9](_?[0-9])*)$/.test(word)) {
      return { t: "integer", value: Number(word.replaceAll("_", "")) };
    }
    if (/^0x[0-9a-fA-F](_?[0-9a-fA-F])*$/.test(word)) {
      return { t: "integer", value: parseInt(word.slice(2).replaceAll("_", ""), 16) };
    }
    if (/^0o[0-7](_?[0-7])*$/.test(word)) {
      return { t: "integer", value: parseInt(word.slice(2).replaceAll("_", ""), 8) };
    }
    if (/^0b[01](_?[01])*$/.test(word)) {
      return { t: "integer", value: parseInt(word.slice(2).replaceAll("_", ""), 2) };
    }
    if (/^[+-]?(inf|nan)$/.test(word) || /^[+-]?(0|[1-9](_?[0-9])*)(\.[0-9](_?[0-9])*)?([eE][+-]?[0-9](_?[0-9])*)?$/.test(word)) {
      return { t: "float", value: Number(word.replaceAll("_", "")) };
    }
    if (/^\d{4}-\d{2}-\d{2}/.test(word) || /^\d{2}:\d{2}/.test(word)) {
      return { t: "datetime", value: word };
    }
    throw this.fail("invalid string\nexpected `\"`, `'`", start);
  }

  skipBlank(): void {
    for (;;) {
      this.ws();
      this.comment();
      if (this.ch() === "\n" || this.ch() === "\r") {
        this.i++;
        continue;
      }
      return;
    }
  }
}

function insert(table: TomlTable, key: string[], entry: TomlEntry, lx: Lexer): void {
  let current = table;
  for (const part of key.slice(0, -1)) {
    let found = current.entries.find((e) => e.key === part);
    if (found === undefined) {
      found = { key: part, line: entry.line, keyLine: entry.keyLine, value: null, table: { entries: [], line: entry.line } };
      current.entries.push(found);
    }
    if (found.table === null) {
      throw lx.fail("duplicate key");
    }
    current = found.table;
  }
  const last = key[key.length - 1] ?? "";
  if (current.entries.some((e) => e.key === last)) {
    throw lx.fail(`duplicate key \`${last}\``);
  }
  current.entries.push({ ...entry, key: last });
}

export function parseToml(text: string): TomlParse {
  const lx = new Lexer(text);
  const root: TomlTable = { entries: [], line: 1 };
  let current = root;
  try {
    for (;;) {
      lx.skipBlank();
      if (lx.ch() === undefined) {
        return { ok: true, data: root };
      }
      if (lx.ch() === "[") {
        const line = lx.line();
        lx.i++;
        const array = lx.ch() === "[";
        if (array) {
          lx.i++;
        }
        const key = lx.key();
        if (lx.ch() !== "]") {
          throw lx.fail("invalid table header\nexpected `.`, `]`");
        }
        lx.i++;
        if (array) {
          if (lx.ch() !== "]") {
            throw lx.fail("invalid array of tables header");
          }
          lx.i++;
        }
        lx.eol();
        let t = root;
        for (const part of key) {
          let found = t.entries.find((e) => e.key === part);
          if (found === undefined) {
            found = { key: part, line, keyLine: line, value: null, table: { entries: [], line } };
            t.entries.push(found);
          }
          if (found.table === null) {
            throw lx.fail(`duplicate key \`${part}\``);
          }
          t = found.table;
        }
        current = t;
        continue;
      }
      const keyLine = lx.line();
      const key = lx.key();
      if (lx.ch() !== "=") {
        throw lx.fail("invalid key-value pair\nexpected `.`, `=`");
      }
      lx.i++;
      const valueLine = lx.line();
      lx.ws();
      const v = lx.value();
      insert(current, key, { key: "", line: valueLine, keyLine, value: v, table: null }, lx);
      lx.eol();
    }
  } catch (e) {
    if (e instanceof Fail) {
      return { ok: false, error: e.error };
    }
    return { ok: false, error: { line: lx.line(), message: String(e) } };
  }
}

export function tomlGet(table: TomlTable, key: string): TomlEntry | null {
  return table.entries.find((e) => e.key === key) ?? null;
}

export function tomlString(value: string): string {
  if (value.includes('"') && !value.includes("'") && !value.includes("\n")) {
    return `'${value}'`;
  }
  let out = '"';
  for (const c of value) {
    if (c === '"') {
      out += '\\"';
    } else if (c === "\\") {
      out += "\\\\";
    } else if (c === "\n") {
      out += "\\n";
    } else if (c === "\t") {
      out += "\\t";
    } else if (c === "\r") {
      out += "\\r";
    } else if ((c.codePointAt(0) ?? 0) < 0x20 || c === "\u007f") {
      out += `\\u${(c.codePointAt(0) ?? 0).toString(16).toUpperCase().padStart(4, "0")}`;
    } else {
      out += c;
    }
  }
  return `${out}"`;
}
