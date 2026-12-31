// prim.gp: GLperf script (docs/re-tests.md): OpenGL's primitives and per-vertex data, lighting
// off.  Every primitive type, flat and smooth, colours per facet and per vertex, point sizes, line
// widths and stipples, smoothing, polygon modes on both faces, culling, the polygon stipple, and
// primitives the view volume clips.
//
// Global: one screenful per test with no calibration (Iterations: what is drawn doesn't depend on
// the machine's speed), single-buffered (each test's drawing stays in the front buffer until the
// next test clears the window: Test__ClearBuffers), a 256 x 256 window.
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)

PointsTest { (Objs 64) (Size 1 3 6) (Antialias Off On) (ColorData None PerVertex) }

LinesTest { (Objs 32) (Size 60) (LineWidth 1 3) (Antialias Off On) (ShadeModel GL_FLAT GL_SMOOTH)
            (ColorData PerVertex) }
LinesTest { (Objs 32) (Size 60) (LineWidth 1 2) (LineStipple On) }
LineStripTest { (Objs 32) (Size 40) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }
LineLoopTest { (Objs 32) (Size 40) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }

TrianglesTest { (Objs 24) (Size 400) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData None PerFacet PerVertex) }
TriangleStripTest { (Objs 24) (Size 300) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }
TriangleFanTest { (Objs 24) (Size 300) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }
QuadsTest { (Objs 16) (Size 500) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }
QuadStripTest { (Objs 16) (Size 400) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }
PolygonTest { (Objs 12) (Size 600) (PolygonSides 3 5 9) (ShadeModel GL_FLAT GL_SMOOTH) (ColorData PerVertex) }

// both faces: half the triangles face away
TrianglesTest { (Objs 24) (Size 400) (FacingFront 0.5) (FacingBack 0.5)
                (PolygonModeFront GL_POINT GL_LINE GL_FILL) (PolygonModeBack GL_LINE GL_FILL) }
TrianglesTest { (Objs 24) (Size 400) (FacingFront 0.5) (FacingBack 0.5)
                (CullFace GL_FRONT GL_BACK GL_FRONT_AND_BACK) }
QuadsTest { (Objs 16) (Size 500) (PolygonStipple On) (ColorData PerVertex) }
TrianglesTest { (Objs 24) (Size 400) (Antialias On) (ColorData PerVertex) }

// the view volume: half trivially accepted, half clipped by its sides (ClipObjs: GLperf 3.1.2's
// primitives clip a fraction of their objects; ClipAmount and ClipMode are the images', from
// RasterPos, and stopped gt4's prim with its exit 1 at this TrianglesTest)
TrianglesTest { (Objs 24) (Size 400) (AcceptObjs 0.5) (RejectObjs 0.0) (ClipObjs 0.5) (ColorData PerVertex) }
LinesTest { (Objs 32) (Size 60) (AcceptObjs 0.5) (RejectObjs 0.0) (ClipObjs 0.5) (ColorData PerVertex) }
