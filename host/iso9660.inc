;
; iso9660.inc - a folder as a CD image (host/iso9660.asm): what its callers need
;

%ifndef ISO9660_INC
%define ISO9660_INC 1

; a build: what is asked, and what came of it (iso_build)
struc iso_t
  .now:     resq 1                                ; in: the guest's date (sys/ds1216.asm rtc_date):
                                                  ;   no file's is later on the disc, ...
  .years:   resd 1                                ; in: ... and one that is moves back so many years
  .err:     resd 1                                ; Windows' error: the failure's, or the first one's
                                                  ;   left out
  .base:    resq 1                                ; the image, mapped read-only,
  .size:    resq 1                                ;   its bytes, whole 2048-byte blocks,
  .file:    resq 1                                ;   and its file (iso_free: closing it deletes it)
  .nfiles:  resd 1                                ; the files in it
  .ndirs:   resd 1                                ; the folders in it, not counting the folder itself
  .nleft:   resd 1                                ; files and folders left out
            resd 1
  .left:    resw 1024                             ; the first one's path (UTF-16, cut to fit)
endstruc

; iso_build's failures (0: done)
ISOE_OPEN     equ 1                               ; the folder can't be read (.err)
ISOE_BIG      equ 2                               ; more than IRIX can read from a CD (2 GiB)
ISOE_MANY     equ 3                               ; too many files or folders, or no memory
ISOE_WRITE    equ 4                               ; the temporary file can't be written (.err)
ISOE_BUG      equ 5                               ; the image isn't what it was laid out to be

extern iso_build, iso_free

%endif
