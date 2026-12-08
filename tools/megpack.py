"""Pack files into a Petroglyph .meg (version 1) archive, the format Universe at War reads.

usage: python megpack.py OUT.meg ROOT
Every file under ROOT is stored under its path relative to ROOT's parent folder's "Data"
convention: ROOT must be a folder whose children are DATA-relative, e.g. ROOT = build/mod
containing Data/Scripts/GUI/MainMenu.lua -> stored as DATA\\SCRIPTS\\GUI\\MAINMENU.LUA.
"""
import os
import struct
import sys
import zlib


def main():
    out, root = sys.argv[1], sys.argv[2]
    entries = []
    for dirpath, _, files in os.walk(root):
        for fn in files:
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, root).replace('/', '\\').upper()
            with open(full, 'rb') as f:
                entries.append((rel, f.read()))
    entries.sort(key=lambda e: e[0])
    names = [e[0].encode('ascii') for e in entries]
    header = struct.pack('<II', len(names), len(names))
    name_table = b''.join(struct.pack('<H', len(n)) + n for n in names)
    data_start = len(header) + len(name_table) + 20 * len(entries)
    records = []
    offset = data_start
    for i, (name, data) in enumerate(entries):
        crc = zlib.crc32(names[i]) & 0xFFFFFFFF
        records.append([crc, 0, len(data), offset, i])
        offset += len(data)
    # The engine binary-searches the file table by CRC.
    records.sort(key=lambda r: r[0])
    for idx, r in enumerate(records):
        r[1] = idx
    with open(out, 'wb') as f:
        f.write(header)
        f.write(name_table)
        for r in records:
            f.write(struct.pack('<IIIII', *r))
        for _, data in entries:
            f.write(data)
    for name, data in entries:
        print(f'{name}  {len(data)}')


if __name__ == '__main__':
    main()
