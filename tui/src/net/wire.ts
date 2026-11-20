import { z } from "zod";

const OptString = z.string().nullable().optional().transform((v) => v ?? null);
const OptBool = z.boolean().optional().transform((v) => v ?? false);

export const SyncNoteWire = z.object({
  baseUpdatedAt: OptString,
  id: z.string(),
  title: OptString,
  content: z.string(),
  isPinned: OptBool,
  isPublic: OptBool,
  isDeleted: z.boolean(),
  createdAt: z.string(),
  updatedAt: z.string(),
});

export type SyncNote = z.infer<typeof SyncNoteWire>;

export const SyncFilePullWire = z.object({
  id: z.string(),
  name: z.string(),
  mimeType: z.string(),
  sizeBytes: z.number().int(),
  url: z.string(),
  thumbnailUrl: OptString,
  isPinned: OptBool,
  isDeleted: z.boolean(),
  createdAt: z.string(),
  updatedAt: z.string(),
});

export const PullResponse = z.object({
  cursor: OptString,
  serverTime: OptString,
  notes: z.array(SyncNoteWire),
  files: z.array(SyncFilePullWire),
});

export const PushResponse = z
  .object({
    serverTime: OptString,
    applied: z
      .object({ notes: z.number().int().optional().default(0), files: z.number().int().optional().default(0) })
      .nullable()
      .optional()
      .transform((v) => v ?? null),
    notes: z.array(SyncNoteWire).nullable().optional().transform((v) => v ?? null),
  })
  .passthrough();

export type SyncFilePush = {
  id: string;
  name: string;
  ext: string;
  mimeType: string;
  sizeBytes: number;
  hasThumbnail: boolean;
  isPinned: boolean;
  isDeleted: boolean;
  createdAt: string;
  updatedAt: string;
};

export function noteToWire(n: SyncNote): Record<string, unknown> {
  return {
    baseUpdatedAt: n.baseUpdatedAt,
    id: n.id,
    title: n.title,
    content: n.content,
    isPinned: n.isPinned,
    isPublic: n.isPublic,
    isDeleted: n.isDeleted,
    createdAt: n.createdAt,
    updatedAt: n.updatedAt,
  };
}
