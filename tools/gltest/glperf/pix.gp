// pix.gp: GLperf script (docs/re-tests.md): OpenGL's pixel paths.  glDrawPixels in every
// format and type, zoomed, with the transfer's scales and biases, pixel maps, swapped bytes and
// LSB-first bitmaps; glCopyPixels of colour, depth and stencil, zoomed; glReadPixels in every
// format and type from the front buffer; glBitmap and bitmap text (glCallLists); EXT_histogram's
// histogram and minmax; and the raster position.
(Iterations 1) (Reps 1) (DoubleBuffer False) (WindowWidth 256) (WindowHeight 256)

DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32)
                 (ImageFormat GL_RGB GL_RGBA GL_LUMINANCE GL_LUMINANCE_ALPHA GL_RED GL_GREEN GL_BLUE GL_ALPHA
                              GL_ABGR_EXT)
                 (ImageType GL_UNSIGNED_BYTE GL_FLOAT) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA)
                 (ImageType GL_BYTE GL_UNSIGNED_SHORT GL_SHORT GL_UNSIGNED_INT GL_INT
                            GL_UNSIGNED_BYTE_3_3_2_EXT GL_UNSIGNED_SHORT_4_4_4_4_EXT) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_DEPTH_COMPONENT GL_STENCIL_INDEX)
                 (ImageType GL_UNSIGNED_BYTE GL_UNSIGNED_SHORT GL_FLOAT) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (PixelZoomX 1.0 2.0 -1.5) (PixelZoomY 1.0 3.0 -2.0) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (RedScale 0.5) (GreenBias 0.25) (BlueScale 2.0) (AlphaBias -0.1) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (MapColor True) (RtoRMapSize 16 256) (GtoGMapSize 16) (BtoBMapSize 64) (AtoAMapSize 2) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA)
                 (ImageType GL_UNSIGNED_SHORT GL_UNSIGNED_INT) (ImageSwapBytes True) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (DrawPixelsWidth 30) (DrawPixelsHeight 20) (ImageAlignment 1 8) }

CopyPixelsTest { (Objs 4) (CopyPixelsWidth 64) (CopyPixelsHeight 48) (CopyPixelsType GL_COLOR GL_DEPTH GL_STENCIL) }
CopyPixelsTest { (Objs 4) (CopyPixelsWidth 64) (CopyPixelsHeight 48) (PixelZoomX 2.0 -1.0) (PixelZoomY 1.5) }
CopyPixelsTest { (Objs 4) (CopyPixelsWidth 64) (CopyPixelsHeight 48) (MapColor True) (RtoRMapSize 32) }

ReadPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32)
                 (ImageFormat GL_RGB GL_RGBA GL_LUMINANCE GL_LUMINANCE_ALPHA GL_RED GL_ALPHA GL_ABGR_EXT)
                 (ImageType GL_UNSIGNED_BYTE GL_FLOAT) (ReadBuffer GL_FRONT) }
ReadPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA)
                 (ImageType GL_UNSIGNED_SHORT GL_UNSIGNED_INT GL_UNSIGNED_BYTE_3_3_2_EXT) (ReadBuffer GL_FRONT) }
ReadPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_DEPTH_COMPONENT GL_STENCIL_INDEX)
                 (ImageType GL_UNSIGNED_INT GL_FLOAT) (ReadBuffer GL_FRONT) }

BitmapTest { (Objs 32) (ImageWidth 24) (ImageHeight 16) (ImageLSBFirst False True) (ColorData None PerRasterPos) }
TextTest { (Objs 8) (CharFont f8x13 timR24 helvR18) (CharsPerString 16) }

DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (Histogram True) (HistogramWidth 64) (HistogramSink False True) }
DrawPixelsTest { (Objs 4) (ImageWidth 48) (ImageHeight 32) (ImageFormat GL_RGBA) (ImageType GL_UNSIGNED_BYTE)
                 (Minmax True) (MinmaxSink False True) }
