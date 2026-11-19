import { Buffer, type Rect } from "./buffer";

export class Frame {
  buffer: Buffer;
  cursor: [number, number] | null = null;

  constructor(area: Rect) {
    this.buffer = new Buffer(area);
  }

  area(): Rect {
    return this.buffer.area;
  }

  setCursor(x: number, y: number): void {
    this.cursor = [x, y];
  }
}
