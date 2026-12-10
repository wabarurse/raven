/// The PDF shader: one textured quad per picture of a PDF page, the whole page's raster or one tile of it, placed in page units through
/// the page's transform (the arithmetic of the paper and the ink around it). The quad carries its own rectangle and the part of its
/// texture to show (for a tile: the middle, without the gutter), and it has NO edge of its own: neighbouring tiles abut exactly
/// (every rectangle edge is a multiple of the tile's span, which is a power of two) and the only antialiased edge is the page's.
/// The texture is premultiplied, opaque, mipmapped and sampled trilinearly with anisotropy.
extension ShaderSource {
  static let pdfBody = """
  // One quad: the rectangle it covers in page units (x0, y0, x1, y1) and the part of its texture it shows (u0, v0, u1, v1). 32 bytes;
  // mirrors PDFQuadParams in PDFRenderResources.swift field for field.
  struct PDFQuadParams {
    float4 rect;
    float4 uv;
  };

  struct PDFOut {
    float4 position [[position]];
    float2 local;            // page units from the page's top-left, for the page's edge
    float2 uv;
  };

  vertex PDFOut pdfQuadVertex(uint vid [[vertex_id]], constant PageUniforms &u [[buffer(0)]], constant PDFQuadParams &p [[buffer(1)]]) {
    float2 corner = float2(float(vid & 1u), float(vid >> 1));
    float2 local = mix(p.rect.xy, p.rect.zw, corner);
    float2 view = u.originInView + local * u.scale;
    PDFOut out;
    out.position = float4(view.x / u.viewport.x * 2.0 - 1.0, 1.0 - view.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.local = local;
    out.uv = mix(p.uv.xy, p.uv.zw, corner);
    return out;
  }

  fragment float4 pdfFragment(PDFOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]], constant PDFQuadParams &p [[buffer(1)]],
                              texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {
    float4 c = tex.sample(smp, in.uv);   // premultiplied, opaque
    return c * edgeCoverage(in.local, u.size, u.scale * u.pixelsPerPoint);
  }
  """

  static let pdf = common + pdfBody
}
