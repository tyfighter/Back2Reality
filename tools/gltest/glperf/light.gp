// light.gp: GLperf script (docs/re-tests.md): OpenGL's lighting.  Infinite and local lights,
// one to eight, normals per facet and per vertex, the local viewer, two-sided lighting, the colour
// material's modes and faces, the specular term and the shininess, and lit points and lines.
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)

TrianglesTest { (Objs 24) (Size 400) (NormalData PerFacet PerVertex) (InfiniteLights 1 2 8)
                (ShadeModel GL_FLAT GL_SMOOTH) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (LocalLights 1 3) (LocalViewer Off On) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (InfiniteLights 2) (LocalLights 2) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (InfiniteLights 1) (TwoSided Off On)
                (FacingFront 0.5) (FacingBack 0.5) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (InfiniteLights 1) (ColorData PerVertex)
                (ColorMaterialMode GL_EMISSION GL_AMBIENT GL_DIFFUSE GL_SPECULAR GL_AMBIENT_AND_DIFFUSE) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (InfiniteLights 1) (ColorData PerVertex)
                (TwoSided On) (FacingFront 0.5) (FacingBack 0.5) (ColorMaterialSide GL_BACK GL_FRONT_AND_BACK) }
TrianglesTest { (Objs 24) (Size 400) (NormalData PerVertex) (InfiniteLights 1) (LocalViewer On)
                (SpecularComponent Off On) (Shininess 0 5 128) }
QuadStripTest { (Objs 16) (Size 400) (NormalData PerVertex) (InfiniteLights 1) (LocalLights 1) }
LinesTest { (Objs 32) (Size 60) (NormalData PerVertex) (InfiniteLights 1) }
PointsTest { (Objs 64) (Size 4) (NormalData PerVertex) (InfiniteLights 1) }
