import { requireNativeModule } from 'expo'

/**
 * Module-level (view-independent) native functions on TwozeroPencilkit.
 * iOS-only — callers are already behind the engine's Platform.OS === 'ios'
 * gate.
 */
type TwozeroPencilkitModule = {
  /**
   * Rasterize every page of a PDF to page-0001.png … page-NNNN.png inside
   * outputDir (created if needed). Returns file:// URIs in page order.
   */
  rasterizePdf(
    pdfPath: string,
    outputDir: string,
    dpi: number,
  ): Promise<{ pageCount: number; pagePaths: string[] }>

  /**
   * Compose pages into one US-Letter PDF at outputPath. Each page draws its
   * preview composite (or background, or stays blank) aspect-fit. Pass ''
   * (not null) for missing paths. Resolves the output file:// URI.
   */
  exportPagesToPdf(
    pages: { previewPath: string; backgroundPath: string }[],
    outputPath: string,
  ): Promise<string>
}

let cached: TwozeroPencilkitModule | null = null

export function pencilkitModule(): TwozeroPencilkitModule {
  if (!cached) cached = requireNativeModule<TwozeroPencilkitModule>('TwozeroPencilkit')
  return cached
}
