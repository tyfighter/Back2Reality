# ge8prom.py -- the RealityEngine GE8 board EEPROM image (usr/gfx/ucode/RE/GE8prom.u).
#
# Layout (from the IP15 PROM's ioprom_copy_gfx_eeprom and the image itself):
#   0x00     header: w0 & 0xffff = 0x11EE, w1 = length (0x40000), w2 = byte sum of
#            0x10..length-1 (0 in the shipped file), w3 = 0xC (revision 12)
#   0x10     MIPS entry (copied to DIRECT_MEM 0xB0580000, called at 0xB0580010)
#   0x15F60  CP ucode: size word, then raw big-endian words (dispatch table + uops)
#   H        GE header: text size, text address, data size, data address.  H is the CP
#            ucode's end rounded up to 16 bytes: 0x1FF80 in IRIX 5.3's image, 0x20060 in
#            patch 918's (its CP ucode is 0xE4 bytes longer), 0x1FFB0 in one more of the
#            collection's (INFERRED from the six files that keep the CP at 0x15F60;
#            build/re/ucode_versions' older revisions have another layout)
#   H + 0x10 GE text (raw little-endian i860; word 0 = bootstrap length, then the
#            bootstrap; entry = text + 0x40), followed by the GE data
#
# Run as a script to write the CP image and an i860 COFF of the GE code (for IDA's
# coff_dump.idc / tport_names.idc):  python ge8prom.py GE8prom.u <outdir>
import struct, sys, os

def ge_header(image):
    n, = struct.unpack('>I', image[0x15F60:0x15F64])
    return (0x15F64 + n + 15) & ~15

def ge_sections(image):
    h = ge_header(image)
    tsz, tva, dsz, dva = struct.unpack('>4I', image[h:h + 16])
    if tva != 0xFFE20000 or dva != 0xFFE27000 or h + 16 + tsz > len(image):
        sys.exit('ge8prom: no GE header at 0x%X (text %08X, data %08X): another layout' % (h, tva, dva))
    text = image[h + 16:h + 16 + tsz]
    data = image[h + 16 + tsz:h + 16 + tsz + dsz].ljust(dsz, b'\0')
    return tva, text, dva, data

def cp_ucode(image):
    n, = struct.unpack('>I', image[0x15F60:0x15F64])
    return image[0x15F64:0x15F64 + n]

def load(ge, path):
    """Put the textport GE text and data into a GE object with load(address, bytes) and cpu.pc
    (the retired Python model's; repipe's C GE has neither) and set pc to the entry."""
    image = open(path, 'rb').read()
    tva, text, dva, data = ge_sections(image)
    ge.load(tva, text); ge.load(dva, data)
    ge.cpu.pc = tva + 0x40
    return image

def coff(image):
    """Minimal i860 COFF (big-endian headers, as the IRIX ge.u files use)."""
    tva, text, dva, data = ge_sections(image)
    fh = struct.pack('>HHIIIHH', 0x14D, 2, 0, 0, 0, 28, 0)
    ah = struct.pack('>HHIIIIII', 0x108, 0, len(text), len(data), 0, tva + 0x40, tva, dva)
    off = 20 + 28 + 2 * 40
    sec = lambda n, va, sz, p, fl: struct.pack('>8sIIIIIIHHI', n, va, va, sz, p, 0, 0, 0, 0, fl)
    return fh + ah + sec(b'.text', tva, len(text), off, 0x20) + sec(b'.data', dva, len(data), off + len(text), 0x40) + text + data

# GE packets the textport CP handlers build (see cpdis.py output of the CP image):
#   p_hi 02 GE_INIT -> GE command 0x000: [1, ge_count, ge_index, rm_count, 0]
#   p_hi 06 setup   -> 0x4F0: [mode, xres, yres, pixel_depth, tiles_per_line, console]
#                      pixel_depth 0 small / 1 medium / 2 large (PROM calcframebuffer)
#   p_hi 07 char    -> 0x4F4: [character]
#   p_hi 08 ping    -> 0x4DC: [value]  (echoed to MPG reg 0x63, ODMA word count)
def ge_init(rm_count=1, ge_count=1, ge_index=0): return (0x000, [1, ge_count, ge_index, rm_count, 0])
def setup(xres=1280, yres=1024, pixel_depth=0, rm_count=1, console=1):
    return (0x4F0, [0, xres, yres, pixel_depth, xres // (80 * rm_count), console])
def char(c): return (0x4F4, [ord(c)])
def ping(v): return (0x4DC, [v])

if __name__ == '__main__':
    image = open(sys.argv[1], 'rb').read()
    os.makedirs(sys.argv[2], exist_ok=True)
    open(os.path.join(sys.argv[2], 'tport_cp.bin'), 'wb').write(cp_ucode(image))
    open(os.path.join(sys.argv[2], 'tport_ge.coff'), 'wb').write(coff(image))
    print('wrote tport_cp.bin, tport_ge.coff')
