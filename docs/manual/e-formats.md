# Appendix E. Video Formats

<!-- ix video format: list; format file: list -->
This appendix lists the video formats that are supplied for the display generator in IRIX 6.5.
Earlier releases contain most of them. The files are in the directory */usr/gfx/ucode/RE/dg2/vof*.
[Chapter 12, “Video Formats”](12-video.md) explains the terms.

## Timing

[Table E-1](#tab-formats-timing) shows the timing of each format. The columns have these meanings:

* *Picture* is the size of the visible picture in pixels. For stereo formats of the new style, it is
  the size of each view.
* *Total* is the length of a line in pixel clocks and the number of lines in a frame, with the
  blanking intervals and all fields.
* *Rate* is the number of frames per second. If a frame has several fields, their number stands
  before it.
* *Depth* is the largest pixel size in the frame buffer with one, two and four raster memory boards:
  small (S), medium (M) or large (L). A dash means that the picture does not fit. The values apply
  if the managed area is not larger than the picture.

<a id="tab-formats-timing"></a>**Table E-1** Timing of the Supplied Formats

<!-- ix 640x480_60; 1025x768_60; 1280x1024_72; 1600x1200_60; 1920x1080_60; 1025x768_96s;
     640x486_30i; 1280x1024_failsafe -->
<!-- table wide w=108,69,75,66,57,54,* tight -->
| Format | Picture | Total | Pixel Clock (MHz) | Line Rate (kHz) | Rate (Hz) | Depth |
|---|---|---|---|---|---|---|
| **Standard Formats** | | | | | | |
| 640x480_60 | 640 × 480 | 800 × 525 | 25.200 | 31.50 | 60 | L / L / L |
| 640x496_60 | 640 × 496 | 800 × 525 | 25.200 | 31.50 | 60 | L / L / L |
| 640x512_60 | 640 × 512 | 800 × 555 | 26.640 | 33.30 | 60 | L / L / L |
| 640x640_60 | 640 × 640 | 830 × 674 | 33.565 | 40.44 | 60 | M / L / L |
| 640x1024_60 | 640 × 1024 | 840 × 1,065 | 53.676 | 63.90 | 60 | L / L / L |
| 720x544_60 | 720 × 512 | 900 × 537 | 28.998 | 32.22 | 60 | M / L / L |
| 745x224_60 | 745 × 224 | 950 × 420 | 23.940 | 25.20 | 60 | L / L / L |
| 800x600_60 | 800 × 600 | 1,000 × 630 | 37.800 | 37.80 | 60 | M / L / L |
| 850x850_60 | 850 × 850 | 1,100 × 895 | 59.070 | 53.70 | 60 | S / M / L |
| 960x620_60 | 960 × 620 | 1,260 × 720 | 54.432 | 43.20 | 60 | M / L / L |
| 960x680_50 | 960 × 680 | 1,260 × 726 | 45.738 | 36.30 | 50 | M / L / L |
| 960x680_60 | 960 × 680 | 1,260 × 720 | 54.432 | 43.20 | 60 | M / L / L |
| 1025x768_60 | 1025 × 768 | 1,320 × 813 | 64.390 | 48.78 | 60 | S / M / L |
| 1200x900_72 | 1200 × 900 | 1,565 × 937 | 105.581 | 67.46 | 72 | S / M / L |
| 1280x960_76 | 1280 × 960 | 1,660 × 1,005 | 126.791 | 76.38 | 76 | S / M / L |
| 1280x1024_50 | 1280 × 1024 | 1,680 × 1,047 | 87.948 | 52.35 | 50 | S / M / L |
| 1280x1024_60 | 1280 × 1024 | 1,680 × 1,065 | 107.352 | 63.90 | 60 | S / M / L |
| 1280x1024_72 | 1280 × 1024 | 1,690 × 1,069 | 130.076 | 76.97 | 72 | S / M / L |
| 1280x1024_failsafe | 1280 × 1024 | 1,680 × 1,065 | 107.352 | 63.90 | 60 | S / M / L |
| 1600x1200_50 | 1600 × 1200 | 2,085 × 1,250 | 130.312 | 62.50 | 50 | – / S / M |
| 1600x1200_60 | 1600 × 1200 | 2,085 × 1,250 | 156.375 | 75.00 | 60 | – / S / M |
| 1920x1080_60 | 1920 × 1080 | 2,370 × 1,125 | 159.975 | 67.50 | 60 | – / S / M |
| **Stereo Formats** | | | | | | |
| 640x512_120s | 640 × 512 | 800 × 1,126 | 54.048 | 67.56 | 2 × 60 | L / L / L |
| 815x611_120s | 815 × 611 | 1,065 × 1,300 | 83.070 | 78.00 | 2 × 60 | M / L / L |
| 960x680_108s | 960 × 680 | 1,255 × 1,440 | 97.589 | 77.76 | 2 × 54 | M / L / L |
| 1025x768_96s | 1025 × 768 | 1,335 × 1,614 | 103.425 | 77.47 | 2 × 48 | S / M / L |
| 1280x492_120s | 1280 × 1024 | 1,680 × 1,066 | 107.453 | 63.96 | 2 × 60 | S / M / L |
| 1280x492_120st | 1280 × 1024 | 1,680 × 1,066 | 107.453 | 63.96 | 2 × 60 | S / M / L |
| 1280x512_120s | 1280 × 1024 | 1,680 × 1,106 | 111.485 | 66.36 | 2 × 60 | S / M / L |
| **Interlaced Formats** | | | | | | |
| 640x486_30i | 640 × 486 | 780 × 525 | 12.285 | 15.75 | 2 × 30 | L / L / L |
| 645x486_30i | 645 × 486 | 780 × 525 | 12.285 | 15.75 | 2 × 30 | M / L / L |
| 770x576_25i | 770 × 576 | 950 × 625 | 14.844 | 15.62 | 2 × 25 | M / L / L |
| 960x802_30i | 960 × 802 | 1,180 × 875 | 30.975 | 26.25 | 2 × 30 | S / M / L |
| 1025x768_30i | 1025 × 767 | 1,320 × 837 | 33.145 | 25.11 | 2 × 30 | S / M / L |
| 1075x512_30i | 1075 × 512 | 1,250 × 675 | 25.312 | 20.25 | 2 × 30 | M / L / L |
| 1280x960_30i | 1280 × 960 | 1,620 × 1,023 | 49.718 | 30.69 | 2 × 30 | S / M / L |
| 1280x1024_30i | 1280 × 1024 | 1,580 × 1,131 | 53.609 | 33.93 | 2 × 30 | S / M / L |
| 1920x1035_30i | 1920 × 1035 | 2,200 × 1,125 | 74.250 | 33.75 | 2 × 30 | – / S / M |
| 1920x1035_30ik | 1920 × 1035 | 2,200 × 1,125 | 74.250 | 33.75 | 2 × 30 | – / S / M |
| 1920x1152_25i | 1920 × 1152 | 2,300 × 1,250 | 71.875 | 31.25 | 2 × 25 | – / S / M |
| 1920x1152_25ik | 1920 × 1152 | 2,300 × 1,249 | 71.817 | 31.23 | 2 × 25 | – / S / M |
| **Field Sequential Formats** | | | | | | |
| 640x480_180q | 640 × 480 | 880 × 1,560 | 82.368 | 93.60 | 3 × 60 | L / L / L |
| 875x808_180qi | 875 × 808 | 1,070 × 2,652 | 85.129 | 79.56 | 6 × 30 | S / M / L |
| 1025x946_180qi | 1025 × 946 | 1,300 × 3,066 | 119.574 | 91.98 | 6 × 30 | S / M / L |
| 1280x1024_180qi | 1280 × 1024 | 1,640 × 3,276 | 161.179 | 98.28 | 6 × 30 | S / M / L |
| **Framelock Formats** | | | | | | |
| 1280x1024_25f | 1280 × 1024 | 1,800 × 2,500 | 112.500 | 62.50 | 2 × 25 | S / M / L |
| 1280x1024_30f | 1280 × 1024 | 1,680 × 2,100 | 105.840 | 63.00 | 2 × 30 | S / M / L |
| 1280x1024_50f | 1280 × 1024 | 1,800 × 1,250 | 112.500 | 62.50 | 50 | S / M / L |
| 1280x1024_60f | 1280 × 1024 | 1,680 × 1,050 | 105.840 | 63.00 | 60 | S / M / L |

1280x1024_failsafe is the same as 1280x1024_60, except for two settings of the genlock circuit. The
picture of 720x544_60 has 512 lines in spite of its name.

The directory also contains *dg21130x5_60*, a picture of 1130 × 5 pixels with the timing of
1280x1024_60. Up to IRIX 6.0.1, 1280x960_180qi was the only field sequential format with interlace.
The three formats in the table replaced it in IRIX 6.1, which also added 1920x1080_60.

## Information for the Software

[Table E-2](#tab-formats-info) shows some of the fields from [Table
12-9](12-video.md#tab-video-info) for each format:

* *Monitor* is the constant that **getmonitor()** returns, from the file */usr/include/gl/get.h*.
  Formats without an entry contain `SGI_VIDEO_FORMAT_OTHER`, or –1 in the case of 720x544_60 and
  800x600_60.
* *HLIST* is the number of words that the HLIST can carry out in each line.
* *Cursor* contains the values of `cursor_fudge_x` and `cursor_fudge_y`.
* *Composite* is the origin of the composite output. A dash means that the format cannot be used
  with it.
* *Bits* is the largest pixel size on the video bus with one raster memory board. A dash means that
  one board is not sufficient.

<a id="tab-formats-info"></a>**Table E-2** Information in the Supplied Formats

<!-- table w=99,54,36,57,54,* tight -->
| Format | Monitor | HLIST | Cursor | Composite | Bits |
|---|---|---|---|---|---|
| 640x480_60 | `VGA` | 6 | 115, 0 | – | 42 |
| 640x496_60 | `VGA` | 6 | 115, 0 | – | 42 |
| 640x512_60 | `PR60` | 5 | 110, 0 | – | 42 |
| 640x640_60 | – | 5 | 150, 0 | – | 42 |
| 640x1024_60 | – | 3 | 155, –511 | – | 42 |
| 720x544_60 | – | 5 | 130, 0 | – | 42 |
| 745x224_60 | – | 8 | 165, 0 | 8, 1 | 42 |
| 800x600_60 | – | 4 | 150, 0 | – | 42 |
| 850x850_60 | – | 3 | 210, 0 | – | 42 |
| 960x620_60 | – | 5 | 250, 0 | 8, 1 | 42 |
| 960x680_50 | – | 6 | 250, 0 | 8, 1 | 42 |
| 960x680_60 | – | 5 | 250, 0 | 8, 1 | 42 |
| 1025x768_60 | `IRIS3K` | 4 | 190, 0 | 3, 1 | 42 |
| 1200x900_72 | – | 3 | 300, 0 | 25, 2 | 42 |
| 1280x960_76 | – | 2 | 325, 0 | 16, 2 | 32 |
| 1280x1024_50 | – | 4 | 330, 0 | 16, 2 | 42 |
| 1280x1024_60 | `HZ60` | 3 | 330, 0 | 16, 2 | 42 |
| 1280x1024_72 | `HZ72` | 2 | 350, 0 | 18, 2 | 32 |
| 1280x1024_failsafe | `HZ60` | 3 | 330, 0 | 16, 2 | 42 |
| 1600x1200_50 | – | 3 | 410, 0 | 25, 2 | 32 |
| 1600x1200_60 | – | 2 | 410, 0 | 25, 2 | 26 |
| 1920x1080_60 | – | 2 | 385, 0 | 25, 2 | – |
| 640x512_120s | – | 1 | 110, –512 | – | 42 |
| 815x611_120s | – | 2 | 200, –611 | 3, 2 | 42 |
| 960x680_108s | – | 2 | 245, –680 | 8, 2 | 42 |
| 1025x768_96s | – | 2 | 255, –768 | 8, 1 | 42 |
| 1280x492_120s | `STR_RECT` | 3 | 330, –532 | 17, 2 | 42 |
| 1280x492_120st | `STR_RECT` | 3 | 330, 0 | 17, 2 | 42 |
| 1280x512_120s | – | 3 | 330, –512 | 17, 2 | 32 |
| 640x486_30i | `NTSC` | 11 | 5, 1 | – | 42 |
| 645x486_30i | `NTSC` | 10 | 5, 1 | – | 42 |
| 770x576_25i | `PAL` | 12 | 45, 1 | – | 42 |
| 960x802_30i | – | 7 | 80, 1 | – | 42 |
| 1025x768_30i | – | 9 | 110, 1 | – | 42 |
| 1075x512_30i | – | 6 | 45, 1 | – | 42 |
| 1280x960_30i | `A343` | 7 | 190, 1 | – | 42 |
| 1280x1024_30i | `HZ30` | 5 | 150, 1 | – | 42 |
| 1920x1035_30i | `HDTV` | 3 | 125, 1 | – | 42 |
| 1920x1035_30ik | `HDTV` | 3 | 125, 1 | – | 42 |
| 1920x1152_25i | – | 5 | 205, 1 | – | 42 |
| 1920x1152_25ik | – | 5 | 205, 1 | – | 42 |
| 640x480_180q | – | 2 | 170, 2 | – | 42 |
| 875x808_180qi | – | 1 | 95, 5 | – | 42 |
| 1025x946_180qi | – | 1 | 170, 5 | – | 32 |
| 1280x1024_180qi | – | 1 | 240, 5 | – | – |
| 1280x1024_25f | – | 5 | 390, –1024 | 16, 2 | 32 |
| 1280x1024_30f | – | 3 | 330, –1024 | 16, 2 | 42 |
| 1280x1024_50f | – | 4 | 390, 0 | 16, 2 | 32 |
| 1280x1024_60f | – | 3 | 330, 0 | 16, 2 | 42 |
