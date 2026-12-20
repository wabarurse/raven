export const TITLE_SEPARATOR = " / ";

export type TitleParts = {
  folders: readonly string[];
  name: string;
};

const cleanSegment = (segment: string): string =>
  segment.normalize("NFC").replaceAll("/", "-").replace(/\s+/g, " ").trim();

export const notebookTitle = ({ folders, name }: TitleParts): string =>
  [...folders, name]
    .map(cleanSegment)
    .filter((segment) => segment.length > 0)
    .join(TITLE_SEPARATOR);

export const folderPathOfTitle = (title: string): string[] => title.split(TITLE_SEPARATOR).slice(0, -1);
