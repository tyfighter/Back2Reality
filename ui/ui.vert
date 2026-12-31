// ui.vert - the interface's boxes on their way to the screen (ui/vulkan.asm; ui/ui.inc quad_t)
//
// Everything is a box, an instance of a strip of two triangles.  What of a box lies outside of its
// clip is cut off here, so that one draw call does for all of them.
#version 460
layout(push_constant) uniform View
{
    vec2  g_scale;                                // 2 / width, 2 / height
    float g_gamma;                                // (ui.frag's)
    float g_contrast;
};
layout(location = 0) in ivec4 box;                // left, top, right, bottom, pixels
layout(location = 1) in ivec4 clip;
layout(location = 2) in vec4  colour;             // blue, green, red, alpha
layout(location = 3) in uvec4 kind;               // Q_*, round corners, their radius, the border's width
layout(location = 4) in ivec2 at;                 // where in the atlas
layout(location = 0) flat out vec4  v_box;
layout(location = 1) flat out vec4  v_colour;
layout(location = 2) flat out uvec4 v_kind;
layout(location = 3) flat out ivec2 v_at;

void main()
{
    ivec2 lo = max(box.xy, clip.xy), hi = max(min(box.zw, clip.zw), lo);
    vec2 p = vec2((gl_VertexIndex & 1) != 0 ? hi.x : lo.x, (gl_VertexIndex & 2) != 0 ? hi.y : lo.y);
    gl_Position = vec4(p * g_scale - 1, 0, 1);
    v_box = box;
    v_colour = colour.bgra;
    v_kind = kind;
    v_at = at;
}
