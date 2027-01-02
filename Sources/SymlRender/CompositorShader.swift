extension Compositor {
    /// One full-frame pass: background, shadow, then the recording with rounded corners
    /// and the cursor on it.
    /// Every term is worked out per pixel from closed forms, so there are no
    /// intermediate textures and nothing to allocate per frame.
    static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        // Matches CompositorUniforms in CompositionPlan.swift.
        struct Uniforms {
            float4 backgroundFrom;  // Oklab and straight alpha
            float4 backgroundTo;
            float4 gradient;        // xy: direction / length, z: offset
            float4 rect;            // min x, min y, max x, max y in pixels, y down
            float4 shape;           // corner radius, shadow blur, shadow opacity, shadow offset
            float4 sampling;        // xy: source texels per pixel, z: source holds sRGB values, w: encode output
            float4 crop;            // part of the source shown, xy: top left, zw: size, in 0 to 1
            float4 cursor;          // cursor picture: min x, min y, max x, max y in pixels; all zero for none
            float4 cursorSampling;  // x: level of the cursor picture's mipmaps
        };

        struct VertexOut {
            float4 position [[position]];
        };

        // One triangle that covers the whole target.
        vertex VertexOut compositor_vertex(uint vid [[vertex_id]]) {
            float2 p = float2((vid << 1) & 2, vid & 2);
            VertexOut out;
            out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
            return out;
        }

        // The shadow is a slightly olive black, sRGB (10, 12, 4), stored linear.
        constant float3 shadow_tint = float3(0.0030353, 0.0036765, 0.0012141);

        static float3 oklab_to_linear_srgb(float3 lab) {
            float l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
            float m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
            float s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
            l = l * l * l;
            m = m * m * m;
            s = s * s * s;
            return float3(
                 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
        }

        static float3 srgb_decode(float3 c) {
            c = saturate(c);
            return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
        }

        static float3 srgb_encode(float3 c) {
            c = saturate(c);
            return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
        }

        // Signed distance to a rounded rectangle centred on the origin. Negative inside.
        static float rounded_rect_distance(float2 p, float2 half_size, float radius) {
            float2 q = abs(p) - half_size + radius;
            return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
        }

        // Error function, Abramowitz and Stegun 7.1.27. Maximum error 5e-4.
        static float2 erf_approx(float2 x) {
            float2 a = abs(x);
            float2 d = 1.0 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
            d = d * d;
            return sign(x) * (1.0 - 1.0 / (d * d));
        }

        // How much of a Gaussian-blurred rounded rectangle covers p. The blur
        // separates: along x each row of the shape is one span with a closed-form
        // integral, and along y a few samples of the Gaussian are summed.
        static float rounded_rect_shadow(float2 p, float2 half_size, float radius, float sigma) {
            const int samples = 6;
            float low = max(p.y - half_size.y, -3.0 * sigma);
            float high = min(p.y + half_size.y, 3.0 * sigma);
            if (high <= low) {
                return 0.0;
            }
            float step = (high - low) / float(samples);
            float total = 0.0;
            for (int i = 0; i < samples; i++) {
                float y = low + step * (float(i) + 0.5);
                // Half width of the shape at the row y away from p.
                float inset = max(abs(p.y - y) - (half_size.y - radius), 0.0);
                float span = half_size.x - radius + sqrt(max(radius * radius - inset * inset, 0.0));
                float2 ends = erf_approx((p.x + float2(span, -span)) * (0.7071067812 / sigma));
                float row = 0.5 * (ends.x - ends.y);
                total += row * exp(-0.5 * (y * y) / (sigma * sigma));
            }
            return total * step / (sigma * 2.5066282746);
        }

        static float4 read_encoded(texture2d<float> source, int2 texel) {
            float4 s = source.read(uint2(texel));
            return float4(srgb_encode(s.rgb), s.a);
        }

        // One bilinear tap of the stored sRGB values, with straight alpha. Plain unorm frames
        // give them as they are, so the hardware filters. `_srgb` and float frames are read as
        // light, so the four texels are read, encoded and blended here instead.
        static float4 tap(texture2d<float> source, sampler source_sampler, float2 uv, bool is_encoded) {
            if (is_encoded) {
                return source.sample(source_sampler, uv);
            }
            int2 last = int2(source.get_width(), source.get_height()) - 1;
            float2 position = uv * float2(last + 1) - 0.5;
            float2 base = floor(position);
            float2 f = position - base;
            int2 low = clamp(int2(base), int2(0), last);
            int2 high = clamp(int2(base) + 1, int2(0), last);
            float4 top = mix(read_encoded(source, low), read_encoded(source, int2(high.x, low.y)), f.x);
            float4 bottom = mix(read_encoded(source, int2(low.x, high.y)), read_encoded(source, high), f.x);
            return mix(top, bottom, f.y);
        }

        // The recording at one pixel, as stored sRGB values. Texels are averaged as they are
        // stored, not as light: in light, small dark text on white loses about a quarter of its
        // weight when a recording is drawn smaller, and white text on black gains as much.
        // Every frame format gives the same pixels at any ratio.
        static float4 read_source(texture2d<float> source, sampler source_sampler, float2 uv, float2 pixel_uv,
                                  float2 texels_per_pixel, bool is_encoded) {
            if (max(texels_per_pixel.x, texels_per_pixel.y) <= 1.0) {
                return tap(source, source_sampler, uv, is_encoded);
            }
            // Shrinking: average four taps across the pixel instead of one. They start from the
            // one point a tap has up to 1:1, so a zoom crosses that without a jump in
            // sharpness, and are fully spread from 1.5:1. A slower spread would let thin lines
            // flicker as they move.
            float2 d = 0.25 * pixel_uv * saturate(2.0 * (texels_per_pixel - 1.0));
            return 0.25 * (tap(source, source_sampler, uv + float2(-d.x, -d.y), is_encoded) +
                           tap(source, source_sampler, uv + float2( d.x, -d.y), is_encoded) +
                           tap(source, source_sampler, uv + float2(-d.x,  d.y), is_encoded) +
                           tap(source, source_sampler, uv + float2( d.x,  d.y), is_encoded));
        }

        fragment float4 compositor_fragment(VertexOut in [[stage_in]],
                                            constant Uniforms &u [[buffer(0)]],
                                            texture2d<float> source [[texture(0)]],
                                            sampler source_sampler [[sampler(0)]],
                                            device atomic_uint *found [[buffer(1)]],
                                            texture2d<float> cursor_picture [[texture(1)]],
                                            sampler cursor_sampler [[sampler(1)]]) {
            float2 p = in.position.xy;

            float t = saturate(dot(p, u.gradient.xy) + u.gradient.z);
            float4 lab = mix(u.backgroundFrom, u.backgroundTo, t);
            float4 color = float4(saturate(oklab_to_linear_srgb(lab.xyz)) * lab.w, lab.w);

            float2 lower = u.rect.xy;
            float2 upper = u.rect.zw;
            float2 half_size = 0.5 * (upper - lower);
            float2 centered = p - 0.5 * (lower + upper);
            float radius = min(u.shape.x, min(half_size.x, half_size.y));
            float coverage = saturate(0.5 - rounded_rect_distance(centered, half_size, radius));

            float sigma = u.shape.y;
            float opacity = u.shape.z;
            // Below these the shadow cannot change a stored value, and a tiny sigma would
            // underflow in the Gaussian.
            if (opacity > 1.0e-4 && sigma > 1.0e-3 && coverage < 1.0) {
                float2 below = centered - float2(0.0, u.shape.w);
                // Past 3 sigma from the shape the shadow is under 0.0014, so skip it.
                if (rounded_rect_distance(below, half_size, radius) < 3.0 * sigma) {
                    float shadow = opacity * saturate(rounded_rect_shadow(below, half_size, radius, sigma));
                    color = color * (1.0 - shadow) + float4(shadow_tint * shadow, shadow);
                }
            }

            if (coverage > 0.0) {
                float2 size = upper - lower;
                float2 uv = (p - lower) / size;
                float2 pixel_uv = 1.0 / size;
                // A zoom draws part of the source in the same rectangle. With no zoom the
                // coordinates are left exactly as they were, so the output is too.
                if (u.crop.z < 1.0) {
                    uv = u.crop.xy + uv * u.crop.zw;
                    pixel_uv *= u.crop.zw;
                }
                float4 s = read_source(source, source_sampler, uv, pixel_uv, u.sampling.xy, u.sampling.z > 0.5);
                // Recordings are opaque. See EmptyPixelCheck.
                if (s.a < 0.99) {
                    atomic_store_explicit(&found[0], 1, memory_order_relaxed);
                }
                // One pixel in 64 is enough to tell a picture from a black frame. Once one has
                // said so, the others only read, which many pixels can do at the same time.
                uint2 spot = uint2(p) & 7;
                if (spot.x == 0 && spot.y == 0 && any(s.rgb > 0.0) &&
                    atomic_load_explicit(&found[1], memory_order_relaxed) == 0) {
                    atomic_store_explicit(&found[1], 1, memory_order_relaxed);
                }
                // From here on everything is blended as light.
                s.rgb = srgb_decode(s.rgb) * s.a;
                // The cursor lies on the recording and is clipped with it. A pixel the
                // picture's rectangle covers in part gets that part of the picture.
                float2 in_cursor = min(p - u.cursor.xy, u.cursor.zw - p);
                float cursor_coverage = saturate(min(in_cursor.x, in_cursor.y) + 0.5);
                if (u.cursor.z > u.cursor.x && cursor_coverage > 0.0) {
                    float2 cursor_uv = (p - u.cursor.xy) / (u.cursor.zw - u.cursor.xy);
                    float4 c = cursor_picture.sample(cursor_sampler, cursor_uv, level(u.cursorSampling.x));
                    c *= cursor_coverage;
                    s = c + s * (1.0 - c.a);
                }
                s *= coverage;
                color = s + color * (1.0 - s.a);
            }

            // Premultiplied values are encoded as they are, as `_srgb` targets do in
            // hardware, so every target format stores the same bytes.
            if (u.sampling.w > 0.5) {
                color.rgb = srgb_encode(color.rgb);
            }
            return color;
        }
        """
}
