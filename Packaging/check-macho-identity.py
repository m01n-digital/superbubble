# check-macho-identity.py <signiert> <unsigniert>
# Vergleicht zwei thin arm64-Mach-O-Dateien: alle Segmentinhalte (inkl. __TEXT ab Ende der Load-Commands)
# und __LINKEDIT bis zum Beginn der Signatur müssen gleich sein. In den Load-Commands sind nur die
# Signaturgrößen-Felder erlaubt verschieden (__LINKEDIT vmsize/filesize, LC_CODE_SIGNATURE datasize).
# Exit 0 = identischer Code/Daten, Exit 1 = Abweichung.
import struct, sys

def parse(path):
    d = open(path, 'rb').read()
    magic, _, _, _, ncmds, sizeofcmds = struct.unpack_from('<IiiIII', d, 0)
    assert magic == 0xfeedfacf, f'{path}: kein 64-bit Mach-O'
    off, segs, sig, cmds = 32, {}, None, []
    for _ in range(ncmds):
        cmd, cs = struct.unpack_from('<II', d, off)
        if cmd == 0x19:
            name = d[off+8:off+24].rstrip(b'\0').decode()
            fo, fs = struct.unpack_from('<QQ', d, off+40)
            segs[name] = (fo, fs)
        elif cmd == 0x1d:
            sig = struct.unpack_from('<II', d, off+8)
        cmds.append((cmd, off, cs))
        off += cs
    return d, 32 + sizeofcmds, segs, sig, cmds

da, ha, sa, ga, ca = parse(sys.argv[1])
db, hb, sb, gb, cb = parse(sys.argv[2])
ok = ha == hb and sorted(sa) == sorted(sb) and [c[0] for c in ca] == [c[0] for c in cb]
for name, (fo, fs) in sa.items():
    fo2, fs2 = sb[name]
    if name == '__LINKEDIT':
        ea = ga[0] if ga else fo + fs
        eb = gb[0] if gb else fo2 + fs2
        same = fo == fo2 and da[fo:ea] == db[fo2:eb]
    else:
        start = max(fo, ha)   # __TEXT beginnt bei 0 und enthält den Header
        same = (fo, fs) == (fo2, fs2) and da[start:fo+fs] == db[start:fo2+fs2]
    print(f'  {name}: {"gleich" if same else "VERSCHIEDEN"}')
    ok &= same
allowed = {('__LINKEDIT', 32, 55), ('LC_CODE_SIGNATURE', 12, 15)}
if da[:32] != db[:32]:
    ok = False; print('  Mach-O-Header 0-31: VERSCHIEDEN')
for (cmd, off, cs), (_, off2, cs2) in zip(ca, cb):
    a, b = da[off:off+cs], db[off2:off2+cs2]
    if a == b:
        continue
    diff = [i for i in range(min(cs, cs2)) if a[i] != b[i]]
    label = 'LC_CODE_SIGNATURE' if cmd == 0x1d else (a[8:24].rstrip(b'\0').decode() if cmd == 0x19 else hex(cmd))
    within = any(label == l and lo <= diff[0] and diff[-1] <= hi for l, lo, hi in allowed) and cs == cs2
    print(f'  Load-Command {label}: Byte {diff[0]}-{diff[-1]} verschieden ({"nur Signaturgröße" if within else "NICHT ERLAUBT"})')
    ok &= within
print('ERGEBNIS:', 'identischer Code/Daten, nur Signatur verschieden' if ok else 'ABWEICHUNG')
sys.exit(0 if ok else 1)
