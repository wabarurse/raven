export const PAGE: [number, number] = [300, 400];
export const SQUARE_Y: [number, number] = [40, 100];
export const BAR: [number, number, number, number] = [20, 280, 350, 380];

export function squareX(page: number): number {
  return 20 + 50 * ((Math.max(1, page) - 1) % 4);
}

export function token(page: number): string {
  return `token-${String(page)}`;
}

export function pdf(pagesIn: number): Uint8Array {
  const pages = Math.max(1, pagesIn);
  const objects: string[] = [];
  objects.push("<< /Type /Catalog /Pages 2 0 R >>");
  const kids = Array.from({ length: pages }, (_, i) => `${String(4 + i * 2)} 0 R`);
  objects.push(`<< /Type /Pages /Kids [${kids.join(" ")}] /Count ${String(pages)} >>`);
  objects.push("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>");
  for (let n = 1; n <= pages; n++) {
    const contents = 5 + (n - 1) * 2;
    objects.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${String(PAGE[0])} ${String(PAGE[1])}] /Resources << /Font << /F1 3 0 R >> >> /Contents ${String(contents)} 0 R >>`);
    const bottom = SQUARE_Y[1];
    const [bx0, bx1, by0, by1] = BAR;
    const stream = `0 0 0 rg\n${String(squareX(n))} ${String(PAGE[1] - bottom)} 60 60 re f\n1 0 0 rg\n${String(bx0)} ${String(PAGE[1] - by1)} ${String(bx1 - bx0)} ${String(by1 - by0)} re f\n0 0 0 rg\nBT /F1 18 Tf 20 ${String(PAGE[1] - 200)} Td (page ${String(n)} ${token(n)}) Tj ET\n`;
    objects.push(`<< /Length ${String(stream.length)} >>\nstream\n${stream}endstream`);
  }
  const parts: number[] = [...new TextEncoder().encode("%PDF-1.4\n"), 0x25, 0xe2, 0xe3, 0xcf, 0xd3, 0x0a];
  const add = (s: string): void => {
    parts.push(...new TextEncoder().encode(s));
  };
  const offsets: number[] = [];
  objects.forEach((object, index) => {
    offsets.push(parts.length);
    add(`${String(index + 1)} 0 obj\n${object}\nendobj\n`);
  });
  const xref = parts.length;
  add(`xref\n0 ${String(objects.length + 1)}\n0000000000 65535 f \n`);
  for (const offset of offsets) {
    add(`${String(offset).padStart(10, "0")} 00000 n \n`);
  }
  add(`trailer\n<< /Size ${String(objects.length + 1)} /Root 1 0 R >>\nstartxref\n${String(xref)}\n%%EOF\n`);
  return new Uint8Array(parts);
}
