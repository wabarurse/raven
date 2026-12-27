export const FOLDER_ID_NAMESPACE = "6f1d2c3a-8b4e-5f70-9a12-c3d4e5f60718";
export const MAX_FOLDER_NAME = 200;
export const MAX_NOTEBOOK_TITLE = 500;
export const FOLDER_EDITED_AT = "2000-01-01T00:00:00.000Z";

export type FolderPath = readonly string[];

export const normalizeSegment = (segment: string): string =>
  segment.normalize("NFC").replaceAll("/", "-").replace(/\s+/g, " ").trim();

export const notebookTitle = (fileName: string): string => normalizeSegment(fileName);

export const folderSegments = (relativeFolders: readonly string[]): string[] =>
  relativeFolders.map(normalizeSegment).filter((segment) => segment.length > 0);

export const folderKey = (path: FolderPath): string => path.map((segment) => normalizeSegment(segment).toLowerCase()).join("/");

export const folderLabel = (path: FolderPath): string => path.join(" / ");

const hexToBytes = (hex: string): Uint8Array => {
  const clean = hex.replaceAll("-", "");
  return Uint8Array.from({ length: clean.length / 2 }, (_, index) => Number.parseInt(clean.slice(index * 2, index * 2 + 2), 16));
};

export const uuidV5 = (namespace: string, name: string): string => {
  const hasher = new Bun.CryptoHasher("sha1");
  hasher.update(hexToBytes(namespace));
  hasher.update(new TextEncoder().encode(name));
  const bytes = new Uint8Array(hasher.digest()).slice(0, 16);
  bytes[6] = ((bytes[6] ?? 0) & 0x0f) | 0x50;
  bytes[8] = ((bytes[8] ?? 0) & 0x3f) | 0x80;
  const hex = [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
};

export const folderId = (path: FolderPath): string => uuidV5(FOLDER_ID_NAMESPACE, `goodnotes-folder:${folderKey(path)}`);

export const folderNameProblem = (name: string): string | null => {
  if (name.length === 0) return "empty name";
  if (name.length > MAX_FOLDER_NAME) return `longer than the server's ${String(MAX_FOLDER_NAME)} characters`;
  if (/\p{Cc}/u.test(name)) return "has a control character";
  return null;
};
