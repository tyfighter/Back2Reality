// ui.frag - a pixel of one of the interface's boxes (ui/vulkan.asm; ui/ui.inc quad_t): filled or only
// its border, with round corners; a letter or an icon, whose shape is in the atlas; a picture, which is
// there with its colours; an image
#version 460
layout(push_constant) uniform View
{
    vec2  g_scale;                                // (ui.vert's)
    float g_gamma;                                // of the text: 1 / its gamma,
    float g_contrast;                             //   and how much darker dark letters are made
};
layout(set = 0, binding = 0) uniform sampler2D g_atlas;
layout(set = 1, binding = 0) uniform sampler2D g_image;
layout(location = 0) flat in vec4  v_box;
layout(location = 1) flat in vec4  v_colour;
layout(location = 2) flat in uvec4 v_kind;
layout(location = 3) flat in ivec2 v_at;
layout(location = 0) out vec4 o_colour;
const uint BOX = 0, TEXT = 1, MASK = 2, IMAGE = 3, FOOT = 4, PICTURE = 5;

float sat(float x) { return clamp(x, 0, 1); }

// A letter's shape as it has to be blended: Windows blends colours, not light, which makes dark letters
// too heavy and light ones too thin.  Dark ones get more contrast first, as DirectWrite does it.
float ink(float a, vec3 colour)
{
    float light = dot(colour, vec3(.25, .5, .25));
    float k = g_contrast * sat(3 - 4 * dot(colour, vec3(.3, .59, .11)));
    a = a * (k + 1) / (a * k + 1);
    return mix(1 - pow(1 - a, g_gamma), pow(a, g_gamma), light);
}

void main()
{
    vec2 p = gl_FragCoord.xy, size = v_box.zw - v_box.xy;
    vec4 c = v_colour;
    float a;
    if (v_kind.x == TEXT || v_kind.x == MASK)
    {
        a = texelFetch(g_atlas, v_at + ivec2(p) - ivec2(v_box.xy), 0).r;
        if (v_kind.x == TEXT) a = ink(a, c.rgb);
    }
    else if (v_kind.x == PICTURE)                 // blue, green, red, how opaque: side by side
    {
        ivec2 t = v_at + (ivec2(p) - ivec2(v_box.xy)) * ivec2(4, 1);
        c.b = texelFetch(g_atlas, t, 0).r;
        c.g = texelFetch(g_atlas, t + ivec2(1, 0), 0).r;
        c.r = texelFetch(g_atlas, t + ivec2(2, 0), 0).r;
        a = texelFetch(g_atlas, t + ivec2(3, 0), 0).r;
    }
    else if (v_kind.x == FOOT)                    // what a quarter of a circle leaves of its square
    {
        vec2 m = vec2(v_kind.y != 0 ? v_box.z : v_box.x, v_box.y);
        a = sat(.5 + length(p - m) - size.y);
    }
    else                                          // how far outside of the box (inside: below 0)
    {
        vec2 m = p - v_box.xy - size / 2;
        float r = (v_kind.y >> ((m.x > 0 ? 1 : 0) + (m.y > 0 ? 2 : 0)) & 1) != 0 ? v_kind.z : 0;
        vec2 e = abs(m) - size / 2 + r;
        float d = min(max(e.x, e.y), 0) + length(max(e, 0)) - r;
        a = sat(.5 - d);
        if (v_kind.w != 0) a -= sat(.5 - d - v_kind.w);
        if (v_kind.x == IMAGE)                    // (in the one of its sizes that is as large)
        {
            vec2 less = textureSize(g_image, 0) / size;
            c.rgb *= textureLod(g_image, (p - v_box.xy) / size, log2(max(less.x, less.y))).rgb;
        }
    }
    a *= c.a;
    o_colour = vec4(c.rgb * a, a);
}
