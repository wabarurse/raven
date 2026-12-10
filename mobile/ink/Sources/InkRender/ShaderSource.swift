/// The Metal shading language source for the page layers, compiled at start-up with
/// `MTLDevice.makeLibrary(source:)`. Kept as a Swift string so the package builds the same under
/// SwiftPM and Xcode, with no .metal build rules; step 3 may move it to a precompiled library.
///
/// Everything is analytic: coverage comes from the distance to an edge or a line measured in
/// device pixels, so edges and rulings are antialiased exactly at any zoom, with no textures and
/// no MSAA.
enum ShaderSource {
  /// Declarations both sources share: the uniforms every page layer reads, and the page-edge coverage.
  static let common = """
  #include <metal_stdlib>
  using namespace metal;

  // Mirrors PageUniforms in PageLayerRenderer.swift field for field (96 bytes).
  struct PageUniforms {
    float2 originInView;     // the page's top-left, in view points
    float2 size;             // the page, in page units
    float2 viewport;         // the view, in points
    float scale;             // view points per page unit (the camera zoom)
    float pixelsPerPoint;    // device pixels per view point
    float4 fill;
    float4 ink;
    float spacing;           // grid cell, page units
    float lineWidth;         // grid line, page units
    float expand;            // the quad grows by this many view points on every side
    float shadowAlpha;
    float shadowBlur;        // view points
    float pad0;
    float pad1;
    float pad2;
  };

  // 1 inside the page, 0 outside, a one-device-pixel ramp across the edge.
  inline float edgeCoverage(float2 local, float2 size, float devicePxPerUnit) {
    float2 d = min(local, size - local);
    return clamp(min(d.x, d.y) * devicePxPerUnit + 0.5, 0.0, 1.0);
  }

  """

  /// Paper: fill, grid ruling, shadow.
  static let pages = common + """
  struct VertexOut {
    float4 position [[position]];
    float2 local;            // page units, origin at the page's top-left
  };

  vertex VertexOut pageQuadVertex(uint vid [[vertex_id]], constant PageUniforms &u [[buffer(0)]]) {
    float2 corner = float2(float(vid & 1u), float(vid >> 1));
    float2 lo = float2(-u.expand / u.scale);
    float2 hi = u.size + float2(u.expand / u.scale);
    float2 local = mix(lo, hi, corner);
    float2 view = u.originInView + local * u.scale;
    VertexOut out;
    out.position = float4(view.x / u.viewport.x * 2.0 - 1.0, 1.0 - view.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.local = local;
    return out;
  }

  fragment float4 paperFillFragment(VertexOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]]) {
    float a = edgeCoverage(in.local, u.size, u.scale * u.pixelsPerPoint) * u.fill.a;
    return float4(u.fill.rgb * a, a);
  }

  // Exact box-filter coverage of a line of width w (device px) whose centre is d device px from
  // the pixel centre: the overlap of [d - 0.5, d + 0.5] with [-w/2, w/2].
  inline float lineCoverage(float coord, float spacing, float width, float devicePxPerUnit, float pixelsPerPoint) {
    float t = coord / spacing;
    float d = abs(t - round(t)) * spacing * devicePxPerUnit;
    // The width is a fraction of the page width (so it zooms with the page); it is never thinner
    // than half a point (ravenh's floor), which only matters below the fit.
    float w = max(width * devicePxPerUnit, 0.5 * pixelsPerPoint);
    float lo = max(d - 0.5, -0.5 * w);
    float hi = min(d + 0.5, 0.5 * w);
    return clamp(hi - lo, 0.0, 1.0);
  }

  // Zoomed far out the cells shrink to a few pixels: fade the ruling out between 9 and 3 device
  // pixels per cell rather than let it moire. At and above the fit a cell is about 29 px.
  inline float rulingFade(float spacing, float devicePxPerUnit) {
    return smoothstep(3.0, 9.0, spacing * devicePxPerUnit);
  }

  // The lines sit at multiples of the pitch from the page's top-left, including the page's own
  // left and top edge (half of it shows), like ravenh's.
  fragment float4 gridRulingFragment(VertexOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]]) {
    float px = u.scale * u.pixelsPerPoint;
    float cx = lineCoverage(in.local.x, u.spacing, u.lineWidth, px, u.pixelsPerPoint);
    float cy = lineCoverage(in.local.y, u.spacing, u.lineWidth, px, u.pixelsPerPoint);
    float coverage = 1.0 - (1.0 - cx) * (1.0 - cy);
    float a = coverage * rulingFade(u.spacing, px) * u.ink.a * edgeCoverage(in.local, u.size, px);
    return float4(u.ink.rgb * a, a);
  }

  // Horizontal rules only.
  fragment float4 linedRulingFragment(VertexOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]]) {
    float px = u.scale * u.pixelsPerPoint;
    float cy = lineCoverage(in.local.y, u.spacing, u.lineWidth, px, u.pixelsPerPoint);
    float a = cy * rulingFade(u.spacing, px) * u.ink.a * edgeCoverage(in.local, u.size, px);
    return float4(u.ink.rgb * a, a);
  }

  // A soft drop shadow: the signed distance to the page's rectangle, nudged down a little,
  // turned into an alpha that falls off over shadowBlur points.
  fragment float4 pageShadowFragment(VertexOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]]) {
    float2 half_ = 0.5 * u.size;
    float2 q = abs(in.local - half_ - float2(0.0, 3.0 / u.scale)) - half_;
    float outside = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0);
    float t = clamp(outside * u.scale / u.shadowBlur, 0.0, 1.0);
    float a = u.shadowAlpha * (1.0 - t) * (1.0 - t);
    return float4(0.0, 0.0, 0.0, a);
  }
  """

  /// Ink: one instanced quad per quadratic segment, the distance to the swept circles in the
  /// fragment shader. See `ShaderSource+Strokes.swift`.
  static let strokes = common + strokeBody

  /// A tool's ring on the page (the eraser's area): a quad around the centre, the ring and its halo analytic in device
  /// pixels. Its own uniforms: it needs no page.
  static let cursor = """
  #include <metal_stdlib>
  using namespace metal;

  // Mirrors RingUniforms in CursorRingRenderer.swift field for field (32 bytes).
  struct RingUniforms {
    float2 centre;           // view points
    float2 viewport;         // view points
    float radius;            // view points: the edge of the area (radius in page units times the zoom)
    float pixelsPerPoint;
    float pad0;
    float pad1;
  };

  struct RingOut {
    float4 position [[position]];
    float2 offset;           // view points from the centre
  };

  vertex RingOut cursorRingVertex(uint vid [[vertex_id]], constant RingUniforms &u [[buffer(0)]]) {
    float2 corner = float2(float(vid & 1u), float(vid >> 1)) * 2.0 - 1.0;
    float reach = u.radius + 5.0;
    float2 offset = corner * reach;
    float2 view = u.centre + offset;
    RingOut out;
    out.position = float4(view.x / u.viewport.x * 2.0 - 1.0, 1.0 - view.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.offset = offset;
    return out;
  }

  // The area is a faint tint inside a light ring whose OUTER edge is the area's edge (half coverage at exactly radius x zoom
  // device pixels from the centre), with a dark halo just outside it so the ring shows on paper and on ink alike.
  fragment float4 cursorRingFragment(RingOut in [[stage_in]], constant RingUniforms &u [[buffer(0)]]) {
    float d = length(in.offset) * u.pixelsPerPoint;
    float r = u.radius * u.pixelsPerPoint;
    float inside = clamp(0.5 - (d - r), 0.0, 1.0);
    float band = inside * clamp(0.5 + (d - (r - 2.0)), 0.0, 1.0);
    float halo = clamp(0.5 - (d - (r + 1.5)), 0.0, 1.0) * clamp(0.5 + (d - r), 0.0, 1.0);
    float tint = 0.06 * inside;
    float3 rgb = float3(tint);
    float a = tint;
    float lightAlpha = 0.92 * band;
    rgb = float3(lightAlpha) + rgb * (1.0 - lightAlpha);
    a = lightAlpha + a * (1.0 - lightAlpha);
    float haloAlpha = 0.5 * halo;
    rgb = rgb * (1.0 - haloAlpha);
    a = haloAlpha + a * (1.0 - haloAlpha);
    return float4(rgb, a);
  }
  """

  /// Every source the context compiles, in order.
  static let all = [pages, strokes, cursor]
}
