//
//  Film grain as a Core Image kernel.
//
//  Every previous attempt composited a noise *texture* over the picture, and that
//  is what an overlay is by definition: one image laid on another. No amount of
//  blurring or channel mixing escapes it, because the noise is generated without
//  ever looking at the pixel it lands on.
//
//  A real negative has no overlay. The image *is* the grains. What the eye reads
//  as film is the consequence of three physical facts, and all three need the
//  per-pixel access only a kernel gives:
//
//    1. Granularity follows exposure. Developed silver is a counting process, so
//       its variance depends on how much light arrived. Clear film has nothing to
//       clump and saturated film is uniformly black; the structure lives in
//       between. Here that is sqrt(L*(1-L)), the shape of Poisson noise once the
//       tone curve has mapped it to display values.
//
//    2. Crystals come in a range of sizes. A single scale reads as a screen. Three
//       octaves of value noise, each half the amplitude and twice the frequency of
//       the last, give the irregular clumping of a real emulsion.
//
//    3. The three dye layers are independent. Colour film grain is never neutral.
//       Each channel is sampled from a different place in the noise field, then
//       pulled back toward luminance - fully independent channels would read as
//       digital chroma noise, which is the opposite error.
//
//  The noise field is deterministic in image coordinates, so the preview and the
//  saved file carry the same grain rather than a different draw each frame.
//

#include <metal_stdlib>
#include <CoreImage/CoreImage.h>

using namespace metal;

/// Grain, deliberately written in the plainest form Core Image will accept.
///
/// Three earlier versions of this function were rejected at load with
/// `CIKernel error 1`, and the rejection took the whole library down with it -
/// zebras and peaking included, even though their own code was untouched. Nothing
/// said so: kernels load lazily, the grain path falls back silently, and the
/// fallback is plausible enough to pass for the real thing. Every complaint about
/// "the grain" for days was in fact a complaint about the fallback.
///
/// So: no helper functions, no loops, no branches. Two octaves written out by
/// hand. It is repetitive, and repetition is the price of it running at all.

extern "C" float4 filmGrain(coreimage::sampler src,
                            float amount,
                            float grainSize,
                            float chroma,
                            coreimage::destination dest)
{
    float2 dc = dest.coord();
    float4 color = src.sample(src.transform(dc));

    float scale = max(grainSize, 0.5f);

    // --- fine octave, three channels from three offsets of one field ---
    float2 p = dc / scale;
    float2 i = floor(p);
    float2 f = fract(p);
    float2 w = f * f * (3.0f - 2.0f * f);

    float2 ha = fract(i * float2(127.1f, 311.7f));
    ha += dot(ha, ha + 34.23f);
    float2 hb = fract((i + float2(1.0f, 0.0f)) * float2(127.1f, 311.7f));
    hb += dot(hb, hb + 34.23f);
    float2 hc = fract((i + float2(0.0f, 1.0f)) * float2(127.1f, 311.7f));
    hc += dot(hc, hc + 34.23f);
    float2 hd = fract((i + float2(1.0f, 1.0f)) * float2(127.1f, 311.7f));
    hd += dot(hd, hd + 34.23f);

    float fine = mix(mix(fract(ha.x * ha.y), fract(hb.x * hb.y), w.x),
                     mix(fract(hc.x * hc.y), fract(hd.x * hd.y), w.x), w.y);

    // --- coarse octave, rotated as well as offset ---
    //
    // Offsetting alone was not enough: both octaves sample a lattice aligned to the
    // pixel axes, so their cells stayed parallel and the interference between them
    // read as a regular weave once the amplitude was high enough to see. Rotating
    // the coarse field by about 31 degrees leaves the two grids sharing no
    // direction, and the pattern stops resolving into anything the eye can follow.
    float2 r = dc / (scale * 2.7f) + float2(41.7f, 17.3f);
    float2 q = float2(r.x * 0.857f - r.y * 0.515f,
                      r.x * 0.515f + r.y * 0.857f);
    float2 j = floor(q);
    float2 g = fract(q);
    float2 v = g * g * (3.0f - 2.0f * g);

    float2 ka = fract(j * float2(269.5f, 183.3f));
    ka += dot(ka, ka + 21.11f);
    float2 kb = fract((j + float2(1.0f, 0.0f)) * float2(269.5f, 183.3f));
    kb += dot(kb, kb + 21.11f);
    float2 kc = fract((j + float2(0.0f, 1.0f)) * float2(269.5f, 183.3f));
    kc += dot(kc, kc + 21.11f);
    float2 kd = fract((j + float2(1.0f, 1.0f)) * float2(269.5f, 183.3f));
    kd += dot(kd, kd + 21.11f);

    float coarse = mix(mix(fract(ka.x * ka.y), fract(kb.x * kb.y), v.x),
                       mix(fract(kc.x * kc.y), fract(kd.x * kd.y), v.x), v.y);

    // Two grain sizes at once: one scale alone reads as a repeating screen, while
    // a fine layer over a coarser one gives the irregular clumping of emulsion.
    float mono = (fine * 0.68f + coarse * 0.32f) - 0.5f;

    // Colour without being chroma noise. The three dye layers of a colour film
    // grain independently, so the speckle is never quite neutral - but fully
    // independent channels read as digital noise, which is the opposite mistake.
    float3 n = float3(mono,
                      mix(mono, fract(fine * 7.31f) - 0.5f, clamp(chroma, 0.0f, 1.0f)),
                      mix(mono, fract(coarse * 5.17f) - 0.5f, clamp(chroma, 0.0f, 1.0f)));

    // Granularity against exposure: nothing in clear film, nothing in saturation,
    // everything in the density between them.
    float luma = dot(color.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    float density = sqrt(max(luma * (1.0f - luma), 0.0f)) * 2.0f;

    return float4(clamp(color.rgb + n * amount * density, 0.0f, 1.0f), color.a);
}

/// Diagonal stripes over anything about to clip.
///
/// A viewfinder cannot show you a blown highlight - it is white on a screen whose
/// white is the same white. Zebras are the only way to see the difference between
/// "bright" and "gone", and they have to be applied to the *preview only*: baking
/// them into a file would be vandalism.
///
/// Stripes move with the diagonal so they read against horizontal and vertical
/// edges alike, and they alternate black and white so they stay visible whichever
/// they are covering.
extern "C" float4 zebraStripes(coreimage::sampler src,
                               float threshold,
                               coreimage::destination dest)
{
    float2 dc = dest.coord();
    float4 color = src.sample(src.transform(dc));

    float luma = dot(color.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    if (luma < threshold) {
        return color;
    }

    float stripe = fract((dc.x + dc.y) / 14.0f);
    float3 bar = stripe < 0.5f ? float3(0.0f) : float3(1.0f);
    return float4(bar, color.a);
}

static inline float lumaAt(coreimage::sampler s, float2 p) {
    float4 c = s.sample(p);
    return dot(c.rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

/// Paints the edges that are actually sharp.
///
/// Manual focus on a phone screen is guesswork: the display is too small to see
/// the moment a subject snaps in. Peaking answers that by measuring local
/// contrast - in-focus edges have a steep luminance gradient, out-of-focus ones
/// do not - and colouring the steep ones.
///
/// A centred difference across two pixels rather than a neighbour subtraction:
/// symmetric sampling responds to the edge itself rather than to which side of it
/// the pixel happens to sit on.
extern "C" float4 focusPeaking(coreimage::sampler src,
                               float threshold,
                               coreimage::destination dest)
{
    float2 p = dest.coord();
    float4 color = src.sample(src.transform(p));

    float rx = lumaAt(src, src.transform(p + float2(1.5f, 0.0f)));
    float lx = lumaAt(src, src.transform(p - float2(1.5f, 0.0f)));
    float uy = lumaAt(src, src.transform(p + float2(0.0f, 1.5f)));
    float dy = lumaAt(src, src.transform(p - float2(0.0f, 1.5f)));

    float edge = fabs(rx - lx) + fabs(uy - dy);
    if (edge < threshold) {
        return color;
    }

    float strength = clamp((edge - threshold) * 6.0f, 0.0f, 1.0f);
    return float4(mix(color.rgb, float3(1.0f, 0.15f, 0.35f), strength), color.a);
}

/// What a real lens does that a perfect one does not.
///
/// Three faults, all of which grow with distance from the axis and none of which a
/// phone lens is allowed to have any more:
///
///   **Field curvature.** A lens focuses onto a curved surface while the sensor is
///   flat, so the corners sit slightly off the plane of focus. Modelled here as a
///   blur radius rising with the square of the field height - the same shape the
///   aberration itself follows.
///
///   **Lateral chromatic aberration.** Glass bends short wavelengths harder than
///   long ones, so the three channels land at slightly different heights. Sampling
///   red outward and blue inward along the radius reproduces the fringing, which is
///   why it is invisible at the centre and coloured at the edge.
///
///   **Optical vignetting.** The exit pupil is clipped by the barrel off-axis, so
///   corners receive less light. Separate from the cosine-fourth falloff the
///   vignette control already applies.
///
/// Six taps on a ring rather than a proper Gaussian: this runs on every preview
/// frame, and the difference between six and sixty taps is invisible at the radius
/// corners actually reach.
extern "C" float4 lensCharacter(coreimage::sampler src,
                                float2 center,
                                float fieldRadius,
                                float amount,
                                coreimage::destination dest)
{
    float2 p = dest.coord();
    float2 offset = (p - center) / max(fieldRadius, 1.0f);
    float field = length(offset);

    // Squared: aberrations are negligible over the middle of the frame and climb
    // steeply at the edge. A linear ramp would soften faces in the centre.
    float weight = clamp(field * field, 0.0f, 1.0f);
    float strength = clamp(amount, 0.0f, 1.0f);

    float2 radial = field > 0.0001f ? offset / field : float2(0.0f);

    // Fringing: red thrown out, blue pulled in.
    float fringe = strength * weight * 2.2f;
    float3 color;
    color.r = src.sample(src.transform(p + radial * fringe)).r;
    color.g = src.sample(src.transform(p)).g;
    color.b = src.sample(src.transform(p - radial * fringe)).b;

    // Corner softness.
    float blur = strength * weight * 5.0f;
    if (blur > 0.25f) {
        float3 accumulated = color;
        float count = 1.0f;
        for (int i = 0; i < 6; ++i) {
            float angle = float(i) * 1.0471976f;   // six taps, 60 degrees apart
            float2 tap = float2(cos(angle), sin(angle)) * blur;
            accumulated += src.sample(src.transform(p + tap)).rgb;
            count += 1.0f;
        }
        color = accumulated / count;
    }

    // Optical vignetting, gentle - the dedicated vignette control does the heavy
    // version, this is only the part that belongs to the glass.
    color *= 1.0f - strength * weight * 0.22f;

    return float4(clamp(color, 0.0f, 1.0f), src.sample(src.transform(p)).a);
}

// MARK: - Clarity, texture, dehaze

/// Local contrast: the picture pushed away from a blurred copy of itself.
///
/// The same operation at two radii is two of Lightroom's controls. A wide blur
/// gives Clarity - contrast between areas, the punch of a cloudy sky; a narrow
/// one gives Texture - the grain of skin, bark, fabric. Negative amounts pull
/// towards the blur instead, softening.
///
/// `midtones` above zero spares the extremes, as Clarity does: deep shadows and
/// near-white highlights are left alone, so it adds punch without crushing or
/// clipping anything.
extern "C" float4 localContrast(coreimage::sample_t s,
                                coreimage::sample_t blurred,
                                float amount,
                                float midtones)
{
    float3 detail = s.rgb - blurred.rgb;
    float luma = dot(s.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    float spread = clamp(abs(luma - 0.5f) * 2.0f, 0.0f, 1.0f);
    float weight = mix(1.0f, 1.0f - spread * spread, clamp(midtones, 0.0f, 1.0f));
    float3 color = s.rgb + detail * amount * weight;
    return float4(clamp(color, 0.0f, 1.0f), s.a);
}

/// The darkest channel of each pixel - where haze shows. Clear things almost
/// always have one dark channel; haze lifts all three together.
extern "C" float4 darkChannel(coreimage::sample_t s)
{
    float m = min(s.r, min(s.g, s.b));
    return float4(m, m, m, 1.0f);
}

/// Removes, or adds, a veil of haze.
///
/// `veil` is the dark channel, blurred: how much haze lies over each part of
/// the frame. Removing it follows the haze model - light = scene * t + air *
/// (1 - t) - solved for the scene, with a little saturation given back, since
/// haze washes colour out as well as lifting it. Negative amounts lay a pale
/// veil over the picture instead.
extern "C" float4 dehaze(coreimage::sample_t s,
                         coreimage::sample_t veil,
                         float amount)
{
    float3 color = s.rgb;
    if (amount >= 0.0f) {
        float haze = clamp(veil.r, 0.0f, 0.95f);
        float transmission = max(1.0f - amount * haze * 0.9f, 0.15f);
        float air = 0.92f;
        color = (color - air * (1.0f - transmission)) / transmission;
        float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
        color = mix(float3(luma), color, 1.0f + amount * 0.18f);
    } else {
        color = mix(color, float3(0.86f, 0.88f, 0.90f), -amount * 0.45f);
    }
    return float4(clamp(color, 0.0f, 1.0f), s.a);
}
