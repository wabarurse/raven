/// The image shader: one textured quad per image, placed in page units through the page's transform (so an image goes through exactly the
/// arithmetic of the paper and the ink beneath and above it), turned by its own angle, optionally moved by the lifted selection's
/// similarity (the same four numbers the ink uses), clipped to its page like ink, and antialiased on its own edge in device pixels so a
/// turned picture has no stair-steps. The texture is premultiplied, mipmapped and sampled trilinearly with anisotropy, so a picture
/// shrunk by zoom does not shimmer.
extension ShaderSource {
  static let imageBody = """
  // One image: its middle and half-sizes in page units, the cosine and sine of its angle. 48 bytes; mirrors ImageParams in
  // ImageRenderResources.swift field for field.
  struct ImageParams {
    float2 center;
    float2 halfSize;
    float2 rot;              // cos, sin
    float opacity;
    float pad;
    float4 uvRect;           // the part of the texture that shows: x0, y0, width, height (fractions); 0, 0, 1, 1 is all of it
  };

  struct ImageOut {
    float4 position [[position]];
    float2 local;            // image units from the middle along the image's own axes (x along its width, y along its height)
    float2 uv;
    float2 pagePoint;        // page units, after the lift, for the clip to the page
  };

  inline bool imageLifted(constant PageUniforms &u) {
    return u.transform.x != 1.0 || u.transform.y != 0.0 || u.transform.z != 0.0 || u.transform.w != 0.0;
  }

  vertex ImageOut imageQuadVertex(uint vid [[vertex_id]], constant PageUniforms &u [[buffer(0)]], constant ImageParams &p [[buffer(1)]]) {
    bool lifted = imageLifted(u);
    float k = lifted ? length(u.transform.xy) : 1.0;
    float devicePerUnit = max(u.scale * u.pixelsPerPoint * k, 1e-6);
    float2 corner = float2(float(vid & 1u), float(vid >> 1));
    // One device pixel more on every side, for the antialiased edge.
    float2 h = p.halfSize + 1.0 / devicePerUnit;
    float2 local = mix(-h, h, corner);
    float2 turned = float2(p.rot.x * local.x - p.rot.y * local.y, p.rot.y * local.x + p.rot.x * local.y);
    float2 pagePoint = p.center + turned;
    if (lifted) {
      pagePoint = float2(u.transform.x * pagePoint.x - u.transform.y * pagePoint.y + u.transform.z,
                         u.transform.y * pagePoint.x + u.transform.x * pagePoint.y + u.transform.w);
    }
    float2 view = u.originInView + pagePoint * u.scale;
    ImageOut out;
    out.position = float4(view.x / u.viewport.x * 2.0 - 1.0, 1.0 - view.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.local = local;
    out.uv = p.uvRect.xy + (local / p.halfSize * 0.5 + 0.5) * p.uvRect.zw;
    out.pagePoint = pagePoint;
    return out;
  }

  // 1 inside the picture, 0 outside, a one-device-pixel ramp across its edge; times the same for the page.
  inline float imageCoverage(ImageOut in, constant PageUniforms &u, constant ImageParams &p) {
    float k = imageLifted(u) ? length(u.transform.xy) : 1.0;
    float devicePerUnit = u.scale * u.pixelsPerPoint;
    float2 d = p.halfSize - abs(in.local);
    float own = clamp(min(d.x, d.y) * devicePerUnit * k + 0.5, 0.0, 1.0);
    return own * edgeCoverage(in.pagePoint, u.size, devicePerUnit) * p.opacity;
  }

  fragment float4 imageFragment(ImageOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]], constant ImageParams &p [[buffer(1)]],
                                texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {
    float4 c = tex.sample(smp, clamp(in.uv, p.uvRect.xy, p.uvRect.xy + p.uvRect.zw));   // premultiplied
    return c * imageCoverage(in, u, p);
  }

  // What stands in for a picture whose texture is not ready yet (u.ink is its colour): a flat quad with the picture's own edges, so the
  // ink drawn over it is never over blank paper and nothing jumps when the texture arrives.
  fragment float4 imagePlaceholderFragment(ImageOut in [[stage_in]], constant PageUniforms &u [[buffer(0)]], constant ImageParams &p [[buffer(1)]]) {
    float a = u.ink.a * imageCoverage(in, u, p);
    return float4(u.ink.rgb * a, a);
  }
  """

  static let images = common + imageBody
}
