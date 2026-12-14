#!/usr/bin/env python3
"""Собирает компактную базу производителей по MAC из реестра IEEE.

Использование:
    curl -o oui.csv https://standards-oui.ieee.org/oui/oui.csv
    python3 -I scripts/make-oui.py oui.csv Resources/oui/oui.deflate

Формат результата: raw DEFLATE (без заголовков) текста «AABBCC<TAB>Производитель\\n»,
строки отсортированы по префиксу. Файл общий для macOS и Android.
"""
import csv
import re
import sys
import zlib

# Юридические хвосты, которые только удлиняют название.
SUFFIX = re.compile(
    r"[\s,.]*\b(co\.?,?\s*ltd|co\.?,?\s*limited|company\s+limited|ltd|limited|inc|incorporated|llc|l\.l\.c|"
    r"gmbh(\s*&\s*co\.?\s*kg)?|ag|kg|s\.?a\.?(\s*de\s*c\.?v\.?)?|s\.?r\.?l|s\.?p\.?a|b\.?v|n\.?v|a/s|as|ab|oy|sa|pte|pty|plc|"
    r"corp(oration)?|co|company|kabushiki\s+kaisha|k\.?k)\b[\s,.]*$",
    re.IGNORECASE,
)


def short(name: str) -> str:
    n = " ".join(name.split())
    for _ in range(4):
        m = SUFFIX.search(n)
        if not m or m.start() == 0:
            break
        n = n[: m.start()].rstrip(" ,.-")
    return n or name.strip()


def main(src: str, dst: str) -> None:
    rows = {}
    with open(src, newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            oui = (r.get("Assignment") or "").strip().upper()
            org = (r.get("Organization Name") or "").strip()
            if re.fullmatch(r"[0-9A-F]{6}", oui) and org:
                rows[oui] = short(org).replace("\t", " ")
    if len(rows) < 10000:
        sys.exit(f"подозрительно мало записей: {len(rows)}")
    text = "".join(f"{k}\t{rows[k]}\n" for k in sorted(rows)).encode("utf-8")
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    data = c.compress(text) + c.flush()
    with open(dst, "wb") as f:
        f.write(data)
    print(f"{len(rows)} префиксов, {len(text)} → {len(data)} байт")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
