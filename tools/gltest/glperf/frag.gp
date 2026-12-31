// frag.gp: GLperf script (docs/re-tests.md): OpenGL's per-fragment operations on smooth
// triangles.  The depth test's eight functions (depths at random), the alpha test's, the stencil
// test's (with GLperf's defaults: it sets the function only), blending (each source and
// destination factor against a fixed other one, the constant colour, the EXT blend equations),
// the sixteen logic ops, colour masks, dithering, scissoring and fog's three modes.
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)
(Objs 24) (Size 400) (ColorData PerVertex) (ColorDim 4)

TrianglesTest { (DepthTest GL_NEVER GL_LESS GL_EQUAL GL_LEQUAL GL_GREATER GL_NOTEQUAL GL_GEQUAL GL_ALWAYS)
                (DepthOrder Random) }
TrianglesTest { (DepthTest GL_LESS) (DepthOrder BackToFront FrontToBack) }
TrianglesTest { (AlphaTest GL_NEVER GL_LESS GL_EQUAL GL_LEQUAL GL_GREATER GL_NOTEQUAL GL_GEQUAL GL_ALWAYS)
                (AlphaRef 0.5) }
TrianglesTest { (StencilTest GL_NEVER GL_LESS GL_EQUAL GL_ALWAYS) }

TrianglesTest { (Blend On) (DstBlendFunc GL_ONE_MINUS_SRC_ALPHA)
                (SrcBlendFunc GL_ZERO GL_ONE GL_DST_COLOR GL_ONE_MINUS_DST_COLOR GL_SRC_ALPHA
                              GL_ONE_MINUS_SRC_ALPHA GL_DST_ALPHA GL_ONE_MINUS_DST_ALPHA GL_SRC_ALPHA_SATURATE
                              GL_CONSTANT_COLOR_EXT GL_ONE_MINUS_CONSTANT_COLOR_EXT GL_CONSTANT_ALPHA_EXT
                              GL_ONE_MINUS_CONSTANT_ALPHA_EXT) }
TrianglesTest { (Blend On) (SrcBlendFunc GL_SRC_ALPHA)
                (DstBlendFunc GL_ZERO GL_ONE GL_SRC_COLOR GL_ONE_MINUS_SRC_COLOR GL_SRC_ALPHA
                              GL_ONE_MINUS_SRC_ALPHA GL_DST_ALPHA GL_ONE_MINUS_DST_ALPHA
                              GL_CONSTANT_COLOR_EXT GL_ONE_MINUS_CONSTANT_COLOR_EXT GL_CONSTANT_ALPHA_EXT
                              GL_ONE_MINUS_CONSTANT_ALPHA_EXT) }
TrianglesTest { (Blend On) (SrcBlendFunc GL_ONE) (DstBlendFunc GL_ONE)
                (BlendEquation GL_FUNC_ADD_EXT GL_MIN_EXT GL_MAX_EXT GL_FUNC_SUBTRACT_EXT
                               GL_FUNC_REVERSE_SUBTRACT_EXT GL_LOGIC_OP) }

TrianglesTest { (LogicOp GL_CLEAR GL_AND GL_AND_REVERSE GL_COPY GL_AND_INVERTED GL_NOOP GL_XOR GL_OR
                         GL_NOR GL_EQUIV GL_INVERT GL_OR_REVERSE GL_COPY_INVERTED GL_OR_INVERTED
                         GL_NAND GL_SET) }
TrianglesTest { (ColorMask TTTT TFTF FTFT FFFT TTTF FFFF) }
TrianglesTest { (Dither Off On) }
TrianglesTest { (Scissor On) (ScissorX 40) (ScissorY 60) (ScissorWidth 150) (ScissorHeight 90) }
TrianglesTest { (Fog GL_LINEAR GL_EXP GL_EXP2) (DepthOrder Random) }
LinesTest { (Size 60) (Fog GL_LINEAR GL_EXP) (DepthOrder Random) }
