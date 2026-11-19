import { expect, test } from "bun:test";
import { deflateSync } from "node:zlib";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { decodeSixel } from "../kit/sixel";
import { Screen } from "../kit/term";

test("a sixel band is decoded", () => {
  const image = decodeSixel('"1;1;2;6#1;2;100;0;0#1!2~-');
  expect([image?.width, image?.height]).toEqual([2, 6]);
  expect([...(image?.data.subarray((5 * 2 + 1) * 4, (5 * 2 + 1) * 4 + 4) ?? [])]).toEqual([255, 0, 0, 255]);
});

test("iTerm2 pixels go where text is printed over them", () => {
  const b64 = Buffer.from(encodePng(raster(2, 2, [9, 9, 9, 255]))).toString("base64");
  const s = new Screen(4, 4, [1, 1]);
  s.feed(`\x1b[2;2H\x1b]1337;File=inline=1:${b64}\x07`);
  expect(s.pictureRows()).toEqual([1, 2]);
  s.feed("\x1b[3;2H\x1b[2X");
  expect(s.pictureRows()).toEqual([1]);
});

test("a kitty image is sent in chunks, placed at the cursor and deleted", () => {
  const rgb = new Uint8Array(4 * 2 * 3).fill(200);
  const b64 = Buffer.from(deflateSync(rgb)).toString("base64");
  const s = new Screen(10, 5, [2, 2]);
  s.feed(`\x1b_Ga=t,f=24,s=4,v=2,i=7,o=z,m=1,q=2;${b64.slice(0, 8)}\x1b\\\x1b_Gm=0,q=2;${b64.slice(8)}\x1b\\`);
  expect(s.pictureRows()).toEqual([]);
  s.feed("\x1b[3;2H\x1b_Ga=p,i=7,p=1,c=2,r=1,x=0,y=0,w=4,h=2,C=1,q=2\x1b\\");
  expect(s.pictureRows()).toEqual([2]);
  expect(s.pictureInRows(2, 3)?.width).toBe(4);
  s.feed("\x1b_Ga=d,d=i,i=7,p=1,q=2\x1b\\");
  expect(s.pictureRows()).toEqual([]);
});
