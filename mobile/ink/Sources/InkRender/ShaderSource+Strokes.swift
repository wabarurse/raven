/// The ink shader, written from the maths in `StrokeGeometry` (which holds the Double reference
/// the unit tests check) and kept line for line in step with it.
///
/// One instanced quad per quadratic segment. The vertex stage places the quad over the segment's
/// bounding box (grown by the largest radius and one device pixel) in page units and sends it
/// through the page's transform, so the stroke goes through exactly the same arithmetic as the paper
/// beneath it; a segment whose box is off screen collapses to nothing. The fragment stage finds
/// the signed distance from the pixel to the swept circles (roots of a cubic, bracketed between
/// the roots of its derivative, then bisection and Newton: no division by a leading coefficient that
/// can vanish) and turns it into coverage over one device pixel, so ink is crisp at every zoom and
/// needs no texture. The segments of one stroke are composited as their exact union (the fragment stage
/// reads and writes a per-pixel "largest coverage of this stroke so far" in a second attachment).
extension ShaderSource {
  static let strokeBody = """
  // One segment: three nodes (x, y, radius), a packed colour and flags. 44 bytes; mirrors
  // SegmentInstance in StrokeInstances.swift field for field.
  struct SegmentInstance {
    float ax; float ay; float ar;
    float bx; float by; float br;
    float cx; float cy; float cr;
    uint color;              // r | g << 8 | b << 16 | a << 24, straight sRGB
    uint flags;              // bit 0: last segment of its stroke, bit 1: a dot, bits 2...21: the stroke's token
  };

  struct StrokeVertexOut {
    float4 position [[position]];
    float2 local;            // page units, relative to the segment's start node
    float2 start [[flat]];   // the start node, page units
    float2 q1 [[flat]];      // control node - start node
    float2 q2 [[flat]];      // end node - start node
    float3 radii [[flat]];
    float4 color [[flat]];
    uint flags [[flat]];
  };

  inline float2 placed(float2 p, float4 t) { return float2(t.x * p.x - t.y * p.y + t.z, t.y * p.x + t.x * p.y + t.w); }

  inline StrokeVertexOut strokeVertexBody(uint vid, SegmentInstance s, constant PageUniforms &u) {
    float2 a = float2(s.ax, s.ay);
    float2 b = float2(s.bx, s.by);
    float2 c = float2(s.cx, s.cy);
    float3 radii = float3(s.ar, s.br, s.cr);
    // The lifted selection (the selection layer) is drawn with a similarity: nodes moved, radii scaled. Uniform across the draw,
    // so the branch costs nothing; every other draw has the identity and takes the plain path, bit for bit as before.
    if (u.transform.x != 1.0 || u.transform.y != 0.0 || u.transform.z != 0.0 || u.transform.w != 0.0) {
      a = placed(a, u.transform);
      b = placed(b, u.transform);
      c = placed(c, u.transform);
      radii *= length(u.transform.xy);
    }
    float2 q1 = b - a;
    float2 q2 = c - a;
    float rmax = max(radii.x, max(radii.y, radii.z));
    float devicePerUnit = u.scale * u.pixelsPerPoint;
    float pad = rmax + 1.0 / devicePerUnit;
    float2 lo = min(float2(0.0), min(q1, q2)) - pad;
    float2 hi = max(float2(0.0), max(q1, q2)) + pad;
    float2 corner = float2(float(vid & 1u), float(vid >> 1));
    float2 local = mix(lo, hi, corner);
    float2 view = u.originInView + (a + local) * u.scale;
    float2 viewLo = u.originInView + (a + lo) * u.scale;
    float2 viewHi = u.originInView + (a + hi) * u.scale;
    bool off = viewHi.x < 0.0 || viewHi.y < 0.0 || viewLo.x > u.viewport.x || viewLo.y > u.viewport.y;
    StrokeVertexOut out;
    out.position = off
      ? float4(-2.0, -2.0, 0.0, 1.0)
      : float4(view.x / u.viewport.x * 2.0 - 1.0, 1.0 - view.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.local = local;
    out.start = a;
    out.q1 = q1;
    out.q2 = q2;
    out.radii = radii;
    out.color = unpack_unorm4x8_to_float(s.color);
    out.flags = s.flags;
    return out;
  }

  // Every segment, in order (nothing culled on the CPU).
  vertex StrokeVertexOut strokeSegmentVertex(
      uint vid [[vertex_id]], uint iid [[instance_id]],
      constant PageUniforms &u [[buffer(0)]], device const SegmentInstance *segments [[buffer(1)]]) {
    return strokeVertexBody(vid, segments[iid], u);
  }

  // Only the segments listed in an index buffer (the cells in view at high zoom), in order.
  vertex StrokeVertexOut strokeSegmentIndexedVertex(
      uint vid [[vertex_id]], uint iid [[instance_id]],
      constant PageUniforms &u [[buffer(0)]], device const SegmentInstance *segments [[buffer(1)]],
      device const uint *indices [[buffer(2)]]) {
    return strokeVertexBody(vid, segments[indices[iid]], u);
  }

  inline float cover(float distance, float devicePxPerUnit) {
    return clamp(0.5 - distance * devicePxPerUnit, 0.0, 1.0);
  }

  inline float cubicAt(float4 g, float t) { return ((g.w * t + g.z) * t + g.y) * t + g.x; }

  // The circle of the sweep at parameter t, relative to the start node: its signed distance from p.
  inline float circleDistance(float2 p, float2 q1, float2 s, float3 radii, float t) {
    float2 centre = t * (2.0 * q1 + t * s);
    float r = radii.x + t * (2.0 * (radii.y - radii.x) + t * (radii.x - 2.0 * radii.y + radii.z));
    return length(centre - p) - r;
  }

  // Signed distance from p to the ink of one segment (negative inside); see StrokeGeometry.
  inline float segmentDistance(float2 p, float2 q1, float2 q2, float3 radii) {
    float2 s = q2 - 2.0 * q1;
    float2 k = -p;
    // G(t) - r(t) r'(t) / 2: zero where the circle at t touches the ink's edge (StrokeGeometry).
    float r0 = radii.x, r1 = 2.0 * (radii.y - radii.x), r2 = radii.x - 2.0 * radii.y + radii.z;
    float4 g = float4(dot(k, q1) - 0.5 * r0 * r1,
                      dot(k, s) + 2.0 * dot(q1, q1) - 0.5 * (2.0 * r0 * r2 + r1 * r1),
                      3.0 * dot(q1, s) - 1.5 * r1 * r2,
                      dot(s, s) - r2 * r2);
    float best = min(circleDistance(p, q1, s, radii, 0.0), circleDistance(p, q1, s, radii, 1.0));

    // The roots of G' split [0, 1] into pieces where G is monotone (absent roots: zero-length pieces).
    float qa = 3.0 * g.w, qb = 2.0 * g.z, qc = g.y;
    float disc = qb * qb - 4.0 * qa * qc;
    float t1 = 0.0, t2 = 0.0;
    if (disc > 0.0) {
      float root = sqrt(disc);
      float q = -0.5 * (qb + (qb >= 0.0 ? root : -root));
      float r1 = abs(qa) > 1e-9 ? q / qa : 2.0;
      float r2 = abs(q) > 1e-9 ? qc / q : 2.0;
      t1 = clamp(min(r1, r2), 0.0, 1.0);
      t2 = clamp(max(r1, r2), 0.0, 1.0);
    }
    float4 edges = float4(0.0, t1, t2, 1.0);
    for (int i = 0; i < 3; ++i) {
      float lo = edges[i], hi = edges[i + 1];
      float glo = cubicAt(g, lo);
      float ghi = cubicAt(g, hi);
      if (glo * ghi < 0.0) {
        float bracketLo = lo, bracketHi = hi;
        for (int j = 0; j < 6; ++j) {
          float mid = 0.5 * (lo + hi);
          float gm = cubicAt(g, mid);
          if (gm == 0.0) { lo = mid; hi = mid; break; }
          if (gm * glo < 0.0) { hi = mid; } else { lo = mid; glo = gm; }
        }
        float t = 0.5 * (lo + hi);
        for (int n = 0; n < 2; ++n) {
          float slope = (3.0 * g.w * t + 2.0 * g.z) * t + g.y;
          if (abs(slope) > 1e-12) { t = clamp(t - cubicAt(g, t) / slope, bracketLo, bracketHi); }
        }
        best = min(best, circleDistance(p, q1, s, radii, t));
      }
    }
    return best;
  }

  // The stroke's exact union, composited once. Coverage falls with the distance, so the coverage of
  // the union of a stroke's segments at a pixel is the largest coverage of any of them, however many
  // overlap there (dense nodes, a corner, a hairpin, a stroke crossing itself). A second colour
  // attachment (R32Uint, read back as framebuffer fetch: tile memory on Apple GPUs, never stored)
  // keeps per pixel the token of the stroke that last drew there (20 bits) and the largest coverage
  // it has written so far (12 bits, rounded up). A segment whose coverage does not exceed that writes
  // nothing; one that does writes the alpha that brings the pixel from "covered by m" to "covered by c":
  // over-blending alpha a over a pixel already covered by m leaves 1 - (1 - s m)(1 - a) uncovered, which
  // must equal 1 - s c, so a = s (c - m) / (1 - s m), s being the ink's own opacity times the page's
  // edge coverage. This holds for any opacity s, so translucent ink (a highlighter) needs no change here.
  // Raster order within a pixel is the order of submission, which is the stroke's drawing order.
  constant uint kUnionBits = 12u;
  constant uint kUnionMax = 4095u;

  struct StrokeFragmentOut {
    float4 color [[color(0)]];
    uint unionState [[color(1)]];
  };

  // INK_UNION_FETCH is 1 where the GPU can read a render target in the fragment shader (every Apple GPU of an
  // iOS device and of a Mac). The iOS Simulator cannot: there the shader is compiled with 0 and every segment
  // composites on its own (overlapping segments of one stroke over-blend a little: the step 2 look).
  #ifndef INK_UNION_FETCH
  #define INK_UNION_FETCH 1
  #endif

  fragment StrokeFragmentOut strokeSegmentFragment(
      StrokeVertexOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]]
  #if INK_UNION_FETCH
      , uint previous [[color(1)]]
  #endif
      ) {
  #if !INK_UNION_FETCH
    uint previous = 0u;
  #endif
    float px = u.scale * u.pixelsPerPoint;
    float2 p = in.local;
    StrokeFragmentOut out;
    out.color = float4(0.0);
    out.unionState = previous;
    float coverage = cover(segmentDistance(p, in.q1, in.q2, in.radii), px);
    uint token = in.flags >> 2u;
    float seen = (previous >> kUnionBits) == token ? float(previous & kUnionMax) / float(kUnionMax) : 0.0;
    // Ink never leaves its page: the page's own antialiased edge clips it.
    float opacity = in.color.a * edgeCoverage(in.start + p, u.size, px);
    if (coverage <= seen || opacity <= 0.0) { discard_fragment(); return out; }
    float alpha = opacity * (coverage - seen) / max(1.0 - opacity * seen, 1e-4);
    out.color = float4(in.color.rgb * alpha, alpha);
    out.unionState = (token << kUnionBits) | min(uint(ceil(coverage * float(kUnionMax))), kUnionMax);
    return out;
  }
  """
}
