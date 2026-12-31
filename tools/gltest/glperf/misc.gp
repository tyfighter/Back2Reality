// misc.gp: GLperf script (docs/re-tests.md): how OpenGL's commands reach the pipe.  Display
// lists (compiled, called, compiled and executed), vertex arrays (EXT_vertex_array; GLperf's
// DrawElements is OpenGL 1.1's, which IRIX 6.2 hasn't, so our build has no such property),
// transforms (TransformTest: each kind of matrix, with and without a push and pop around each:
// PushPop is TransformTest's, not the primitives'), and a colour-index window:
// primitives under index masks, logic ops and fog, colour-index glDrawPixels with index shifts,
// offsets and maps, and glCopyPixels.
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)

TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (ExecuteMode Compile CallList CompileExecute) }
TriangleStripTest { (Objs 24) (Size 300) (ColorData PerVertex) (NormalData PerVertex) (InfiniteLights 1)
                    (ExecuteMode CallList) }
TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (VertexArray True) }
TriangleStripTest { (Objs 24) (Size 300) (ColorData PerVertex) (NormalData PerVertex) (InfiniteLights 1)
                    (VertexArray True) }

TransformTest { (Objs 16) (TransformType Translate Rotate Scale Perspective Ortho Ortho2 Frustum)
                (PushPop Off On) }
BitmapTest { (Objs 32) (ImageWidth 16) (ImageHeight 16) (ColorData PerRasterPos) (TexData PerRasterPos)
             (TexTarget GL_TEXTURE_2D) }

// colour index (Rgba False: GLperf opens a colour-index window)
(Rgba False)
TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (ShadeModel GL_FLAT GL_SMOOTH) }
TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (IndexMask 0xffff 0x00f0 0x0f0f) }
TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (LogicOp GL_XOR GL_INVERT GL_AND) }
TrianglesTest { (Objs 24) (Size 400) (ColorData PerVertex) (Fog GL_LINEAR GL_EXP) (DepthOrder Random) }
LinesTest { (Objs 32) (Size 60) (ColorData PerVertex) (LineStipple On) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_COLOR_INDEX)
                 (ImageType GL_UNSIGNED_BYTE GL_UNSIGNED_SHORT GL_BITMAP) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_COLOR_INDEX) (ImageType GL_UNSIGNED_BYTE)
                 (IndexShift 2 -1) (IndexOffset 0 16) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_COLOR_INDEX) (ImageType GL_UNSIGNED_BYTE)
                 (MapColor True) (ItoIMapSize 256) }
CopyPixelsTest { (Objs 4) (CopyPixelsWidth 64) (CopyPixelsHeight 48) (CopyPixelsType GL_COLOR) }
ReadPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_COLOR_INDEX)
                 (ImageType GL_UNSIGNED_BYTE GL_UNSIGNED_SHORT) (ReadBuffer GL_FRONT) }
