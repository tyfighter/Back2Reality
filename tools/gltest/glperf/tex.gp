// tex.gp: GLperf script (docs/re-tests.md): OpenGL's textures.  1D, 2D and 3D (EXT_texture3D)
// textures on triangles, their internal formats, filters (mipmaps; SGIS filter4, the bicubic one;
// detail and sharpen on the magnification side), wrap modes, borders, the environment's functions,
// texture coordinate generation and the LOD; then the loads: glTexImage, subimages and copies
// from the frame buffer, and texture objects (EXT_texture_object).
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)
(Objs 12) (Size 1200) (ColorData PerVertex)

TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 1 2 3 4)
                (TexFunc GL_MODULATE GL_DECAL GL_BLEND GL_REPLACE_EXT) }
TrianglesTest { (TexTarget GL_TEXTURE_1D GL_TEXTURE_3D_EXT) (TexData PerVertex) (TexComps 3 4)
                (TexFunc GL_MODULATE) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 3)
                (TexMinFilter GL_NEAREST GL_LINEAR GL_NEAREST_MIPMAP_NEAREST GL_NEAREST_MIPMAP_LINEAR
                              GL_LINEAR_MIPMAP_NEAREST GL_LINEAR_MIPMAP_LINEAR GL_FILTER4_SGIS)
                (TexMagFilter GL_NEAREST GL_LINEAR) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 3) (TexWidth 16) (TexHeight 16)
                (TexMagFilter GL_FILTER4_SGIS GL_LINEAR_DETAIL_SGIS GL_LINEAR_SHARPEN_SGIS) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 3) (TexBorder 0 1)
                (TexWrapS GL_CLAMP GL_REPEAT) (TexWrapT GL_CLAMP GL_REPEAT) (TexMagFilter GL_LINEAR) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexComps 3)
                (TexGen GL_SPHERE_MAP GL_EYE_LINEAR GL_OBJECT_LINEAR) (NormalData PerVertex) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 3) (TexLOD -2 0 2)
                (TexMinFilter GL_LINEAR_MIPMAP_LINEAR) }
TrianglesTest { (TexTarget GL_TEXTURE_2D) (TexData PerVertex) (TexComps 3) (InfiniteLights 1)
                (NormalData PerVertex) (TexFunc GL_MODULATE) (Fog GL_LINEAR) (DepthOrder Random) }

// the loads (drawn too: each TexImageTest draws nothing of its own, so these are seen in what
// the GEs and the HLE send, and in the triangles above)
TexImageTest { (TexImageTarget GL_TEXTURE_2D) (TexImageWidth 64) (TexImageHeight 64)
               (TexImageComps 1 3 4) }
TexImageTest { (TexImageTarget GL_TEXTURE_1D GL_TEXTURE_3D_EXT) (TexImageWidth 32) (TexImageHeight 32) }
TexImageTest { (TexImageTarget GL_TEXTURE_2D) (TexImageSrc SystemMemory DisplayList TexObj Framebuffer) }
TexImageTest { (TexImageTarget GL_TEXTURE_2D) (TexImageWidth 64) (TexImageHeight 64)
               (SubTexImageWidth 32) (SubTexImageHeight 16) }
