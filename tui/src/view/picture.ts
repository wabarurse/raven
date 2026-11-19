import type { Raster } from "../core/image/raster";

export type PixelGraphics = "kitty" | "iterm2" | "sixel";

export type PixelRows = { t: "pixels"; graphics: PixelGraphics; width: number; height: number; image: Raster; cell: [number, number]; tmux: boolean; id: number };

export type Placement = { area: { x: number; y: number; width: number; height: number }; skip: number; rows: PixelRows };
