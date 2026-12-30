#!/usr/bin/env python3
"""Уменьшает рисунки «Базы знаний»: оставляет в PNG не больше 256 цветов. Вызывается из make-knowledge-pics.swift."""
import struct, sys, zlib
from collections import Counter


def read(p):
    d = open(p, "rb").read(); i = 8; z = b""
    while i < len(d):
        n, t = struct.unpack(">I4s", d[i:i + 8]); c = d[i + 8:i + 8 + n]; i += n + 12
        if t == b"IHDR": w, h, bit, kind, _, _, lace = struct.unpack(">IIBBBBB", c)
        if t == b"IDAT": z += c
    assert bit == 8 and kind in (2, 6) and not lace, p
    b = 4 if kind == 6 else 3; s = w * b; r = zlib.decompress(z); prev = bytearray(s); px = []
    for y in range(h):
        f = r[y * (s + 1)]; q = bytearray(r[y * (s + 1) + 1:(y + 1) * (s + 1)])
        for x in range(s):
            a = q[x - b] if x >= b else 0; u = prev[x]; e = prev[x - b] if x >= b else 0
            if f == 1: q[x] = q[x] + a & 255
            elif f == 2: q[x] = q[x] + u & 255
            elif f == 3: q[x] = q[x] + (a + u >> 1) & 255
            elif f == 4:
                v = a + u - e; pa, pb, pc = abs(v - a), abs(v - u), abs(v - e)
                q[x] = q[x] + (a if pa <= pb and pa <= pc else u if pb <= pc else e) & 255
        px += [bytes(q[x:x + 3]) for x in range(0, s, b)]; prev = q
    return w, h, px


for p in sys.argv[1:]:
    w, h, px = read(p); n = Counter(px); pal = [c for c, _ in n.most_common(256)]
    m = {c: i for i, c in enumerate(pal)}
    for c in n:
        if c not in m: m[c] = min(range(len(pal)), key=lambda i: sum((x - y) ** 2 for x, y in zip(c, pal[i])))
    raw = b"".join(b"\0" + bytes(m[c] for c in px[y * w:(y + 1) * w]) for y in range(h))
    ch = lambda t, c: struct.pack(">I", len(c)) + t + c + struct.pack(">I", zlib.crc32(t + c))
    open(p, "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 3, 0, 0, 0)) + ch(b"PLTE", b"".join(pal)) + ch(b"IDAT", zlib.compress(raw, 9)) + ch(b"IEND", b""))
