;
; icons.inc - the interface's line icons (ui/icons.asm draws them; IC_NAME is an icon's number)
;
; An icon is lines 1.3 units wide with round ends, on a field of 20 x 20.  Its text is SVG's path data
; (M L H V C A Z; capitals: from the field's corner, small letters: from where the pen is), and two letters
; more for what is often wanted: "R x y w h r", a rectangle with corners of radius r, and "O x y r", a circle.
; F in front: filled, without lines; f: filled, and its lines too.  h0 is a dot.  Its numbers are
; twentieths: .05 is the smallest.  "N n d": what follows, up to the next N or the end, n times,
; each time d further down.
;
%ifndef ICONS_INC
%define ICONS_INC 1

%assign IC_N 0
%macro ICON 2
  IC_%1 equ IC_N
  %assign IC_N IC_N + 1
%endmacro

%define P_FOLDER "M3 6.2a1.7 1.7 0 0 1 1.7-1.7h3l1.8 1.9h5.8A1.7 1.7 0 0 1 17 8.1V14a1.7 1.7 0 0 1-1.7 1.7H4.7A1.7 1.7 0 0 1 3 14z"
%define P_SQUARE "M8.5 4.5h-3A1.5 1.5 0 0 0 4 6v8.5A1.5 1.5 0 0 0 5.5 16H14a1.5 1.5 0 0 0 1.5-1.5v-3M16 4l-6.3 6.3"
%define P_CAMERA "M3 7.3a1.7 1.7 0 0 1 1.7-1.7h1.7l1.3-1.8h4.6l1.3 1.8h1.7A1.7 1.7 0 0 1 17 7.3v6.5a1.7 1.7 0 0 1-1.7 1.7H4.7A1.7 1.7 0 0 1 3 13.8z"
%define P_GEAR1  "M8.6 3h2.8l.4 1.9 1.3.7 1.9-.7 1.4 2.4-1.5 1.3v1.6l1.5 1.3-1.4 2.4-1.9-.7-1.3.7-.4 1.9H8.6l-.4-1.9-1.3-.7-1.9.7"
%define P_GEAR2  "-1.4-2.4 1.5-1.3V9L3.6 7.3 5 4.9l1.9.7 1.3-.7z"

%macro ICONS 0
  ICON NONE,    ""
  ICON PLUS,    "M10 4v12M4 10h12"
  ICON MENU,    "M3.5 6h13M3.5 10h13M3.5 14h13"
  ICON LIBRARY, "M4 4v12M7.5 4v12M11 4.7l4.2 11.3"
  ICON OUT,     {P_SQUARE, "M11.8 4H16v4.2"}
  ICON IN,      {P_SQUARE, "M9.7 6.1v4.2h4.2"}
  ICON PLAY,    "fM7 4.6v10.8l8.6-5.4z"
  ICON POWER,   "M10 3v6.4M6.3 5.5a6 6 0 1 0 7.4 0"
  ICON RESTART, "M15.6 10a5.6 5.6 0 1 1-1.7-4M14.2 2.7v3.5h-3.5"
  ICON GEAR,    {"O10 10 2.3", P_GEAR1, P_GEAR2}
  ICON MORE,    "FO4.8 10 1.25O10 10 1.25O15.2 10 1.25"
  ICON MONITOR, "R2.8 4 14.4 9.6 1.5M7.2 16.5h5.6M10 13.6v2.9"
  ICON FULL,    "M3.5 7V3.5H7M13 3.5h3.5V7M16.5 13v3.5H13M7 16.5H3.5V13"
  ICON SIZE,    "M5 15L15 5M10.5 4.5h5v5M9.5 15.5h-5v-5"
  ICON DISC,    "O10 10 6.9O10 10 1.9"
  ICON FOLDER,  P_FOLDER
  ICON SHARED,  {P_FOLDER, "M7.2 11h5.4M10.9 9.3l1.7 1.7-1.7 1.7"}
  ICON CAMERA,  {P_CAMERA, "O10 10.4 2.7"}
  ICON TERM,    "R2.8 4 14.4 12 1.7M6 8l2.2 2L6 12M10.2 12.3h3.6"
  ICON CHIP,    "R5.5 5.5 9 9 1.3M8 3v2.5M12 3v2.5M8 14.5V17M12 14.5V17M3 8h2.5M3 12h2.5M14.5 8H17M14.5 12H17"
  ICON MEMORY,  "R2.8 6 14.4 7 1M6.2 8.5v2M8.8 8.5v2M11.4 8.5v2M14 8.5v2M5 13v2M10 13v2M15 13v2"
  ICON CUBE,    "M10 3l6 3.3v7.4L10 17l-6-3.3V6.3zM4 6.3l6 3.4 6-3.4M10 9.7V17"
  ICON HDD,     "R3 5 14 10 1.6M3 11.3h14M14 13.2h0"
  ICON NET,     "R7.4 3 5.2 4.2 .8R3 12.8 5.2 4.2 .8R11.8 12.8 5.2 4.2 .8M10 7.2V10M5.6 12.8V10h8.8v2.8"
  ICON SOUND,   "M3.6 8v4h2.7l3.5 3V5L6.3 8zM12.6 7.7a3.3 3.3 0 0 1 0 4.6M14.7 5.6a6.2 6.2 0 0 1 0 8.8"
  ICON SERIAL,  "M3 6.7h14l-1.7 6.6H4.7zM7 9.2h0M10 9.2h0M13 9.2h0M8.5 11.2h0M11.5 11.2h0"
  ICON NOTE,    "M4.5 3.8h11v8.4l-4 4h-7zM11.5 16.2v-4h4M7.3 7.2h5.4M7.3 9.9h3"
  ICON DOWN,    "M6 8l4 4 4-4"
  ICON RIGHT,   "M8 6l4 4-4 4"
  ICON LEFT,    "M12 6l-4 4 4 4"
  ICON CLOSE,   "M5.5 5.5l9 9M14.5 5.5l-9 9"
  ICON MIN,     "M5 10h10"
  ICON MAX,     "R5.3 5.3 9.4 9.4 1.3"
  ICON RESTORE, "R5.3 7.3 7.4 7.4 1.2M7.7 5.3h5.4a1.6 1.6 0 0 1 1.6 1.6v5.4"
  ICON CHECK,   "M4.5 10.5l3.6 3.6 7.4-7.8"
  ICON WARN,    "M10 3.2l7.2 12.9H2.8zM10 8v3.9M10 14h0"
  ICON PROM,    "R3.5 6.5 13 7 1M6 6.5V4M9 6.5V4M12 6.5V4M14.6 6.5V4M6 16v-2.5M9 16v-2.5M12 16v-2.5M14.6 16v-2.5M3.5 9a1 1 0 0 1 0 2"
  ICON COMMAND, "M5 6l3 4-3 4M10.5 14h5"
  ICON EJECT,   "M4.5 11.5L10 5l5.5 6.5zM4.5 14.8h11"
  ICON INFO,    "O10 10 7M10 9.3v4M10 6.7h0"
  ICON LOG,     "M5 4h10v12H5zM7.5 7.5h5M7.5 10h5M7.5 12.5h3"
  ICON TAG,     "M3.5 9.6V4h5.7l7.1 7.1-5.6 5.6zO6.6 7 .8"
  ICON COPY,    "R7 7 9.5 9.5 1.5M4.8 13H4.5A1.5 1.5 0 0 1 3 11.5v-7A1.5 1.5 0 0 1 4.5 3h7A1.5 1.5 0 0 1 13 4.5v.3"
  ICON TRASH,   "M4 5.7h12M8 5.7V4.3a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v1.4M5.4 5.7l.7 9.4a1.5 1.5 0 0 0 1.5 1.4h4.8a1.5 1.5 0 0 0 1.5-1.4l.7-9.4M8.4 8.8v4.6M11.6 8.8v4.6"
%endmacro
ICONS

; pictures of several colours: the machines' (chassis.inc; machine.asm pic_of says which one is whose), the logo
PIC_POWER   equ 0                                 ; each kind of machine, in its tower or beside a desk,
PIC_CRIMSON equ 1
PIC_ONYX    equ 2
PIC_KINDS   equ 3
PIC_RACK    equ PIC_KINDS                         ;   and that much more: in its rack
PIC_LOGO    equ PIC_RACK + PIC_KINDS

%endif
