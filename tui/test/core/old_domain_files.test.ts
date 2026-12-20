import { expect, test } from "bun:test";
import { attachmentId, stableFileUrl, stableThumbnailUrl } from "../../src/core/attachments";
import { PROD_API_URL, PUBLIC_URL } from "../../src/net/server";

const ID = "11111111-1111-4111-8111-111111111111";

test("an embed written for the old domain names the same file as one written for the tailnet", () => {
  const old = `${PUBLIC_URL}/api/files/${ID}/content`;
  expect(attachmentId(old)).toBe(ID);
  expect(attachmentId(stableFileUrl(PROD_API_URL, ID))).toBe(ID);
  expect(attachmentId(`file:${ID}`)).toBe(ID);
});

test("a file is fetched from the server in use, whatever address a note names", () => {
  expect(stableFileUrl(PROD_API_URL, ID)).toBe(`https://0x2e82a.tailc92ff8.ts.net:8443/api/files/${ID}/content`);
  expect(stableThumbnailUrl(PROD_API_URL, ID)).toBe(`https://0x2e82a.tailc92ff8.ts.net:8443/api/files/${ID}/thumbnail`);
});
