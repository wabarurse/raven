function percentDecode(data: string): string {
  const bytes: number[] = [];
  const raw = Buffer.from(data, "utf8");
  for (let i = 0; i < raw.length; i++) {
    const b = raw[i] ?? 0;
    const hex = raw.subarray(i + 1, i + 3).toString("latin1");
    if (b === 0x25 && /^[0-9a-fA-F]{2}$/.test(hex)) {
      bytes.push(parseInt(hex, 16));
      i += 2;
    } else {
      bytes.push(b);
    }
  }
  return new TextDecoder("utf-8", { fatal: false }).decode(Uint8Array.from(bytes));
}

export function dataUri(src: string): [string, Uint8Array] | null {
  if (!src.startsWith("data:")) {
    return null;
  }
  const rest = src.slice(5);
  const comma = rest.indexOf(",");
  if (comma === -1) {
    return null;
  }
  const parts = rest.slice(0, comma).split(";");
  const mime = (parts[0] ?? "").toLowerCase();
  const data = rest.slice(comma + 1);
  if (parts.slice(1).some((p) => p.toLowerCase() === "base64")) {
    const compact = data.replace(/\s+/gu, "").replace(/=+$/, "");
    if (!/^[A-Za-z0-9+/]*$/.test(compact) || compact.length % 4 === 1) {
      return null;
    }
    return [mime, Uint8Array.from(Buffer.from(compact, "base64"))];
  }
  return [mime, Uint8Array.from(Buffer.from(percentDecode(data), "utf8"))];
}

export function pictureExtension(bytes: Uint8Array): string {
  const starts = (sig: number[], at = 0): boolean => sig.every((b, i) => bytes[at + i] === b);
  if (starts([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return "png";
  }
  if (starts([0xff, 0xd8, 0xff])) {
    return "jpg";
  }
  if (starts([0x47, 0x49, 0x46, 0x38])) {
    return "gif";
  }
  if (starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], 8)) {
    return "webp";
  }
  return "img";
}
