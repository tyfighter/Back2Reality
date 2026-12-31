# regs.py -- names for the GEF output registers, from the RE diags' tables
# (PGGEFRegs = raster/"PG" registers, MPGGEFRegs = GEF -> MPG commands).  A GEF
# output store goes to 0x2000000 | 0x10000 (MPG side) | format[15:10] | reg << 3.
# Where the textport's use contradicts a diags name it is noted.

RASTER = {
    0x00: 'XY_Poly', 0x01: 'XY_Line', 0x02: 'XY_Point', 0x03: 'XY_Image', 0x04: 'XY_X', 0x05: 'S_TexLoad',
    0x09: 'Thresh1', 0x0a: 'Thresh2', 0x0b: 'Thresh3', 0x0c: 'E1/DYDLeap', 0x0d: 'E1Slope', 0x0e: 'DE1DLeap',
    0x0f: 'E2', 0x10: 'E2Slope', 0x11: 'DE2DLeap', 0x12: 'E3', 0x13: 'E3Slope', 0x14: 'DE3DLeap',
    # 0x17/0x1a/0x1d in format 0xD000 carry the R/G/B start value (0..4095) in the textport
    0x15: 'DRDX', 0x16: 'DRDY', 0x17: 'DRDLeap', 0x18: 'DGDX', 0x19: 'DGDY', 0x1a: 'DGDLeap',
    0x1b: 'DBDX', 0x1c: 'DBDY', 0x1d: 'DBDLeap', 0x1e: 'DADX', 0x1f: 'DADY', 0x20: 'DADLeap',
    0x21: 'Z', 0x22: 'DZDX', 0x23: 'DZDY', 0x24: 'DZDLeap', 0x25: 'W', 0x26: 'DWDX', 0x27: 'DWDY', 0x28: 'DWDLeap',
    0x29: 'S', 0x2a: 'DSDX', 0x2b: 'DSDY', 0x2c: 'DSDLeap', 0x2d: 'T', 0x2e: 'DTDX', 0x2f: 'DTDY', 0x30: 'DTDLeap',
    0x31: 'U', 0x32: 'DUDX', 0x33: 'DUDY', 0x34: 'DUDLeap',
    0x40: 'E4', 0x41: 'XSTART', 0x42: 'LineStp1', 0x43: 'LineStp2', 0x44: 'StpBackground', 0x45: 'Scissor1',
    0x46: 'COVGCtl', 0x47: 'MaskSel1', 0x48: 'Finish', 0x49: 'LoadData', 0x4a: 'Misc', 0x4b: 'XYDiag',
    0x4c: 'LineStpCtl', 0x4d: 'Scissor2', 0x4e: 'MaskSel2', 0x4f: 'Stipple1', 0x50: 'Stipple2',
    0x51: 'StippleInit', 0x52: 'MaskSel3', 0x53: 'MaskSel4', 0x54: 'E1SmpThrh', 0x55: 'E1SmpThrl',
    0x56: 'E2SmpThrh', 0x57: 'E2SmpThrl', 0x58: 'E3SmpThrh', 0x59: 'E3SmpThrl',
    0x7f: 'Passthrough',            # fst.d {value, raster-board register address}
}

MPG = {
    0x10: 'RetraceSeqId', 0x11: 'FeedCP', 0x12: 'FeedCPEnd', 0x20: 'PackerData', 0x21: 'PackerStart',
    0x22: 'Flush', 0x23: 'NoOp', 0x28: 'TruncPad', 0x29: 'Mask', 0x2a: 'ComponentSize', 0x2b: 'StartOffset',
    0x2c: 'Direction', 0x30: 'Endian', 0x31: 'Datastream', 0x3d: 'PackerCtrl', 0x41: 'VCBus', 0x42: 'VCBusFifo',
    0x4a: 'VCBusPush', 0x50: 'HostIntr', 0x60: 'ODMAData', 0x61: 'ODMAOffset', 0x62: 'ODMAPTP',
    0x63: 'ODMAWordCount', 0x64: 'ODMAFlush', 0x65: 'ODMALittleEndian', 0x66: 'ODMASwap',
    0x74: 'EndPacket?',             # diags GEFRegs: End Packet at 0x20183A0
}

def decode(addr):
    """GEF output address -> (side, format, reg, name, high-word flag)."""
    mpg = bool(addr & 0x10000); reg = (addr >> 3) & 0x7f
    name = (MPG if mpg else RASTER).get(reg, '?')
    return ('MPG' if mpg else 'TB', addr & 0xfc00, reg, name, bool(addr & 4))
