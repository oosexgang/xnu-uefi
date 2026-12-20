#!/usr/bin/env python3
"""mksuper.py EXT4 OUT: an Android super (liblp's format, metadata 10.0) with two slots: vendor_a, its image in two
extents in the wrong order, vendor_b empty, odm_a all zeros."""
import struct, sys
img = open(sys.argv[1], 'rb').read()
half = len(img) // 2 // 512 * 512
MAX, slots, sec = 65536, 2, 512
data_at = 1 << 20
rest = len(img) - half
# (the image's second half first on the disk: the extents say the order)
parts = [('vendor_a', [(half, data_at + rest), (rest, data_at)]), ('vendor_b', []), ('odm_a', [(1 << 20, None)])]
pt, xt = b'', b''
xi = 0
for name, ext in parts:
    pt += struct.pack('<36sIIII', name.encode(), 1, xi, len(ext), 0)
    for size, at in ext:
        xt += struct.pack('<QIQI', size // sec, 0 if at is not None else 1, (at or 0) // sec, 0)
        xi += 1
dev = struct.pack('<QIIQ36sI', data_at // sec, 0, 0, data_at + len(img), b'super', 0)
grp = struct.pack('<36sIQ', b'default', 0, 0)
tables = pt + xt + grp + dev
hdr = struct.pack('<IHHI32sI32s', 0x414C5030, 10, 0, 128, b'', len(tables), b'')
hdr += struct.pack('<III', 0, len(parts), 52) + struct.pack('<III', len(pt), xi, 24)
hdr += struct.pack('<III', len(pt) + len(xt), 1, 48) + struct.pack('<III', len(pt) + len(xt) + len(grp), 1, 64)
hdr = hdr.ljust(128, b'\0')
geo = struct.pack('<II32sIII', 0x616C4467, 52, b'', MAX, slots, 4096).ljust(4096, b'\0')
out = bytearray(data_at + len(img))
out[4096:8192] = geo
out[8192:12288] = geo
for s in range(slots):
    m = (hdr + tables).ljust(MAX, b'\0')
    out[12288 + s * MAX:12288 + (s + 1) * MAX] = m
out[data_at:data_at + rest] = img[half:]
out[data_at + rest:] = img[:half]
open(sys.argv[2], 'wb').write(out)
