package com.lucasmoreau.kaona.render

/**
 * The pipeline's GLSL, stage by stage, in the iPhone's order: adaptive base and
 * white balance, then detail, halation, the look, the lens, vignette, black
 * point, grain - and for the viewfinder alone, peaking and zebras.
 */
object Shaders {
    const val VERTEX = """#version 300 es
in vec4 aPosition;
in vec4 aTexCoord;
uniform mat4 uTexMatrix;
out vec2 vTexCoord;
void main() {
    gl_Position = aPosition;
    vTexCoord = (uTexMatrix * aTexCoord).xy;
}
"""

    /** Two coordinates: the camera frame's through its transform, and a sum's as it lies. */
    const val VERTEX_ACCUMULATE = """#version 300 es
in vec4 aPosition;
in vec4 aTexCoord;
uniform mat4 uTexMatrix;
out vec2 vTexCoord;
out vec2 vPlain;
void main() {
    gl_Position = aPosition;
    vTexCoord = (uTexMatrix * aTexCoord).xy;
    vPlain = aTexCoord.xy;
}
"""

    /** A long exposure: the camera's frame added onto the sum of those before it. */
    const val ACCUMULATE = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
precision highp sampler2D;
uniform samplerExternalOES uFrame;
uniform sampler2D uSum;
in vec2 vTexCoord;
in vec2 vPlain;
out vec4 fragColor;
void main() {
    fragColor = vec4(texture(uSum, vPlain).rgb + texture(uFrame, vTexCoord).rgb, 1.0);
}
"""

    /** For passes that read their input the right way up: no matrix. */
    const val VERTEX_PLAIN = """#version 300 es
in vec4 aPosition;
in vec4 aTexCoord;
out vec2 vTexCoord;
void main() {
    gl_Position = aPosition;
    vTexCoord = aTexCoord.xy;
}
"""

    private const val DEVELOP_BODY = """
uniform mat3 uWb;
uniform vec4 uAdaptScale;
uniform float uAdaptBias;
uniform float uExposure;
in vec2 vTexCoord;
out vec4 fragColor;
void main() {
    vec3 c = texture(uTexture, vTexCoord).rgb;
    // The adaptive base: a preset's common starting point, before anything else.
    if (uAdaptScale.w > 0.5) c = clamp(c * uAdaptScale.rgb + uAdaptBias, 0.0, 1.0);
    // Exposure set by hand where the camera cannot: before the light's colour.
    c *= exp2(uExposure);
    // White balance belongs to the light, so it comes before the look.
    c = uWb * c;
    fragColor = vec4(c, 1.0);
}
"""

    const val DEVELOP_EXTERNAL = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
precision highp sampler2D;
uniform samplerExternalOES uTexture;
$DEVELOP_BODY"""

    const val DEVELOP_2D = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uTexture;
$DEVELOP_BODY"""

    /**
     * What a blur starts from. 0: the colour itself. 3: the darkest channel,
     * where haze shows. 4: luminance through halation's two knees at once -
     * the core band in red, the diffuse band in green.
     */
    const val PREPARE = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uSource;
uniform sampler2D uCurves;
uniform int uMode;
in vec2 vTexCoord;
out vec4 fragColor;
float curve(float v, int channel) {
    vec2 at = vec2(clamp(v, 0.0, 1.0) * (255.0 / 256.0) + 0.5 / 256.0, 0.5);
    vec4 t = texture(uCurves, at);
    return channel == 0 ? t.r : t.g;
}
void main() {
    vec3 c = texture(uSource, vTexCoord).rgb;
    vec3 o = c;
    if (uMode == 4) {
        // Clamped first: an unbounded mask would make a whisper of halation a shout.
        float l = clamp(dot(c, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        o = vec3(curve(l, 0), curve(l, 1), 0.0);
    } else if (uMode == 3) {
        o = vec3(min(c.r, min(c.g, c.b)));
    }
    fragColor = vec4(o, 1.0);
}
"""

    /** One direction of a separable Gaussian; [uLod] reads a smaller mip on the way down. */
    const val GAUSSIAN = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uSource;
uniform vec2 uStep;
uniform float uSigma;
uniform int uRadius;
uniform float uLod;
in vec2 vTexCoord;
out vec4 fragColor;
void main() {
    vec3 sum = vec3(0.0);
    float total = 0.0;
    for (int i = -32; i <= 32; i++) {
        if (i < -uRadius || i > uRadius) continue;
        float w = exp(-float(i * i) / (2.0 * uSigma * uSigma));
        sum += w * textureLod(uSource, vTexCoord + float(i) * uStep, uLod).rgb;
        total += w;
    }
    fragColor = vec4(sum / total, 1.0);
}
"""

    /** Clarity and texture: the picture pushed away from a blurred copy of itself. */
    const val LOCAL_CONTRAST = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uSource;
uniform sampler2D uBlurred;
uniform float uAmount;
uniform float uMidtones;
in vec2 vTexCoord;
out vec4 fragColor;
void main() {
    vec3 s = texture(uSource, vTexCoord).rgb;
    vec3 b = texture(uBlurred, vTexCoord).rgb;
    vec3 detail = s - b;
    float luma = dot(s, vec3(0.2126, 0.7152, 0.0722));
    float spread = clamp(abs(luma - 0.5) * 2.0, 0.0, 1.0);
    float weight = mix(1.0, 1.0 - spread * spread, clamp(uMidtones, 0.0, 1.0));
    fragColor = vec4(clamp(s + detail * uAmount * weight, 0.0, 1.0), 1.0);
}
"""

    /** Removes - or lays - a veil of haze, by the haze model solved for the scene. */
    const val DEHAZE = """#version 300 es
precision highp float;
precision highp sampler2D;
uniform sampler2D uSource;
uniform sampler2D uVeil;
uniform float uAmount;
in vec2 vTexCoord;
out vec4 fragColor;
void main() {
    vec3 color = texture(uSource, vTexCoord).rgb;
    if (uAmount >= 0.0) {
        float haze = clamp(texture(uVeil, vTexCoord).r, 0.0, 0.95);
        float transmission = max(1.0 - uAmount * haze * 0.9, 0.15);
        float air = 0.92;
        color = (color - air * (1.0 - transmission)) / transmission;
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        color = mix(vec3(luma), color, 1.0 + uAmount * 0.18);
    } else {
        color = mix(color, vec3(0.86, 0.88, 0.90), -uAmount * 0.45);
    }
    fragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}
"""

    /**
     * Everything after the negative: halation screened in, the look, the lens,
     * vignette, black point, grain, and the viewfinder's marks.
     */
    const val FINAL = """#version 300 es
precision highp float;
precision highp sampler2D;
precision highp sampler3D;
uniform sampler2D uBase;
uniform sampler2D uCore;
uniform sampler2D uDiffuse;
uniform float uHalation;
uniform sampler3D uLut;
uniform float uLutSize;
uniform float uIntensity;
uniform float uLens;
uniform vec2 uTexel;
uniform vec2 uSize;
uniform float uVignette;
uniform sampler2D uCurves;
uniform float uBlack;
uniform float uGrain;
uniform float uGrainSize;
uniform float uGrainChroma;
uniform float uZebra;
uniform float uPeaking;
in vec2 vTexCoord;
out vec4 fragColor;

const vec3 W = vec3(0.2126, 0.7152, 0.0722);

// Screen: addition that rolls off as the pixel underneath approaches white.
vec3 screen(vec3 a, vec3 b) { return 1.0 - (1.0 - a) * (1.0 - b); }

vec3 graded(vec2 uv) {
    vec3 c = texture(uBase, uv).rgb;
    if (uHalation > 0.0) {
        // Warm, weighted the way the dye layers respond: red penetrates deepest.
        vec3 tint = vec3(1.0, 0.38, 0.15);
        float diffuse = texture(uDiffuse, uv).g;
        float core = texture(uCore, uv).r;
        c = screen(tint * diffuse * uHalation * 0.38, c);
        c = screen(tint * core * uHalation, c);
    }
    if (uIntensity > 0.0) {
        // Corners on texel centres, sampled trilinearly, as Core Image samples a cube.
        vec3 cc = clamp(c, 0.0, 1.0);
        vec3 coord = cc * ((uLutSize - 1.0) / uLutSize) + 0.5 / uLutSize;
        c = mix(c, texture(uLut, coord).rgb, uIntensity);
    }
    return c;
}

float curveBlack(float v) {
    return texture(uCurves, vec2(clamp(v, 0.0, 1.0) * (255.0 / 256.0) + 0.5 / 256.0, 0.5)).b;
}

void main() {
    vec2 uv = vTexCoord;
    vec2 px = uv * uSize;
    vec3 c = graded(uv);

    // The lens: fringing, corner softness and the glass's own falloff, all
    // growing with the square of the field height.
    if (uLens > 0.0) {
        vec2 center = uSize * 0.5;
        float fieldRadius = max(length(uSize) * 0.5, 1.0);
        vec2 offset = (px - center) / fieldRadius;
        float field = length(offset);
        float weight = clamp(field * field, 0.0, 1.0);
        float strength = clamp(uLens, 0.0, 1.0);
        vec2 radial = field > 0.0001 ? offset / field : vec2(0.0);
        float fringe = strength * weight * 2.2;
        vec3 col;
        col.r = graded(uv + radial * fringe * uTexel).r;
        col.g = c.g;
        col.b = graded(uv - radial * fringe * uTexel).b;
        float blur = strength * weight * 5.0;
        if (blur > 0.25) {
            vec3 acc = col;
            float count = 1.0;
            for (int i = 0; i < 6; i++) {
                float angle = float(i) * 1.0471976;
                acc += graded(uv + vec2(cos(angle), sin(angle)) * blur * uTexel);
                count += 1.0;
            }
            col = acc / count;
        }
        col *= 1.0 - strength * weight * 0.22;
        c = clamp(col, 0.0, 1.0);
    }

    // Corner darkening, sized from the frame's diagonal so it falls in the same
    // place on the viewfinder and on the file.
    if (uVignette > 0.0) {
        float radius = length(uSize) * 0.42;
        float falloff = 0.55;
        float d = distance(px, uSize * 0.5);
        float v = smoothstep(radius * (1.0 - falloff), radius * (1.0 + falloff), d);
        c *= max(0.0, 1.0 - clamp(uVignette, 0.0, 1.0) * 1.6 * v * 0.62);
    }

    if (uBlack != 0.0) {
        c = vec3(curveBlack(c.r), curveBlack(c.g), curveBlack(c.b));
    }

    // Grain: two octaves of value noise, the coarse one rotated so the grids
    // share no direction, three channels drawn apart and pulled back towards
    // luminance, scaled by density - nothing in clear film or in saturation.
    if (uGrain > 0.0) {
        vec2 dc = px;
        float scale = max(uGrainSize, 0.5);
        vec2 p = dc / scale;
        vec2 i = floor(p);
        vec2 f = fract(p);
        vec2 w = f * f * (3.0 - 2.0 * f);
        vec2 ha = fract(i * vec2(127.1, 311.7)); ha += dot(ha, ha + 34.23);
        vec2 hb = fract((i + vec2(1.0, 0.0)) * vec2(127.1, 311.7)); hb += dot(hb, hb + 34.23);
        vec2 hc = fract((i + vec2(0.0, 1.0)) * vec2(127.1, 311.7)); hc += dot(hc, hc + 34.23);
        vec2 hd = fract((i + vec2(1.0, 1.0)) * vec2(127.1, 311.7)); hd += dot(hd, hd + 34.23);
        float fine = mix(mix(fract(ha.x * ha.y), fract(hb.x * hb.y), w.x),
                         mix(fract(hc.x * hc.y), fract(hd.x * hd.y), w.x), w.y);
        vec2 r = dc / (scale * 2.7) + vec2(41.7, 17.3);
        vec2 q = vec2(r.x * 0.857 - r.y * 0.515, r.x * 0.515 + r.y * 0.857);
        vec2 j = floor(q);
        vec2 g = fract(q);
        vec2 v = g * g * (3.0 - 2.0 * g);
        vec2 ka = fract(j * vec2(269.5, 183.3)); ka += dot(ka, ka + 21.11);
        vec2 kb = fract((j + vec2(1.0, 0.0)) * vec2(269.5, 183.3)); kb += dot(kb, kb + 21.11);
        vec2 kc = fract((j + vec2(0.0, 1.0)) * vec2(269.5, 183.3)); kc += dot(kc, kc + 21.11);
        vec2 kd = fract((j + vec2(1.0, 1.0)) * vec2(269.5, 183.3)); kd += dot(kd, kd + 21.11);
        float coarse = mix(mix(fract(ka.x * ka.y), fract(kb.x * kb.y), v.x),
                           mix(fract(kc.x * kc.y), fract(kd.x * kd.y), v.x), v.y);
        float mono = (fine * 0.68 + coarse * 0.32) - 0.5;
        float chroma = clamp(uGrainChroma, 0.0, 1.0);
        vec3 n = vec3(mono,
                      mix(mono, fract(fine * 7.31) - 0.5, chroma),
                      mix(mono, fract(coarse * 5.17) - 0.5, chroma));
        float luma = dot(c, W);
        float density = sqrt(max(luma * (1.0 - luma), 0.0)) * 2.0;
        c = clamp(c + n * uGrain * density, 0.0, 1.0);
    }

    // Peaking: steep local contrast in the negative is what is in focus.
    if (uPeaking > 0.0) {
        float rx = dot(texture(uBase, uv + vec2(1.5, 0.0) * uTexel).rgb, W);
        float lx = dot(texture(uBase, uv - vec2(1.5, 0.0) * uTexel).rgb, W);
        float uy = dot(texture(uBase, uv + vec2(0.0, 1.5) * uTexel).rgb, W);
        float dy = dot(texture(uBase, uv - vec2(0.0, 1.5) * uTexel).rgb, W);
        float edge = abs(rx - lx) + abs(uy - dy);
        if (edge >= uPeaking) {
            float strength = clamp((edge - uPeaking) * 6.0, 0.0, 1.0);
            c = mix(c, vec3(1.0, 0.15, 0.35), strength);
        }
    }

    // Zebras over anything about to clip.
    if (uZebra > 0.0 && dot(c, W) >= uZebra) {
        float stripe = fract((px.x + px.y) / 14.0);
        c = stripe < 0.5 ? vec3(0.0) : vec3(1.0);
    }

    fragColor = vec4(clamp(c, 0.0, 1.0), 1.0);
}
"""
}
