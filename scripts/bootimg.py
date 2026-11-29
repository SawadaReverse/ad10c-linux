#!/usr/bin/env python3
"""Minimal Android boot image (header v0) unpack/pack, Rockchip-legacy flavour.

unpack IMG OUTDIR       -> kernel, ramdisk, second, header.txt
pack   OUTDIR IMG       <- same files (+ header.txt for addresses/page size)
The id field is SHA1(kernel, len, ramdisk, len, second, len) as AOSP mkbootimg v0.
"""
import hashlib
import struct
import sys
from pathlib import Path

HDR = "<8s10I16s512s32s"   # magic, sizes/addrs..., name, cmdline, id
FIELDS = ["kernel_size", "kernel_addr", "ramdisk_size", "ramdisk_addr",
          "second_size", "second_addr", "tags_addr", "page_size",
          "unused0", "unused1"]


def pad(n, page):
    return (page - n % page) % page


def unpack(img, out):
    d = Path(img).read_bytes()
    v = struct.unpack_from(HDR, d, 0)
    assert v[0] == b"ANDROID!", "bad magic"
    h = dict(zip(FIELDS, v[1:11]))
    page = h["page_size"]
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    off = page
    for part in ("kernel", "ramdisk", "second"):
        n = h[f"{part}_size"]
        (out / part).write_bytes(d[off:off + n])
        off += n + pad(n, page)
    with open(out / "header.txt", "w") as f:
        for k in FIELDS:
            f.write(f"{k}={h[k]:#x}\n")
        f.write(f"name={v[11].rstrip(bytes(1)).decode()}\n")
        f.write(f"cmdline={v[12].rstrip(bytes(1)).decode()}\n")
        f.write(f"id={v[13].hex()}\n")
        f.write(f"image_size={len(d)}\n")


def pack(src, img):
    src = Path(src)
    h = {}
    for line in (src / "header.txt").read_text().splitlines():
        k, _, val = line.partition("=")
        h[k] = val
    page = int(h["page_size"], 16)
    parts = {p: (src / p).read_bytes() if (src / p).exists() else b""
             for p in ("kernel", "ramdisk", "second")}
    vals = [len(parts["kernel"]), int(h["kernel_addr"], 16),
            len(parts["ramdisk"]), int(h["ramdisk_addr"], 16),
            len(parts["second"]), int(h["second_addr"], 16),
            int(h["tags_addr"], 16), page,
            int(h.get("unused0", "0"), 16), int(h.get("unused1", "0"), 16)]
    hdr = bytearray(struct.pack(HDR, b"ANDROID!", *vals,
                                h.get("name", "").encode(),
                                h.get("cmdline", "").encode(), bytes(32)))
    # Rockchip U-Boot 2014.10 (fn @0xb4c8 in this board's loader) verifies:
    # SHA1(kernel,len, ramdisk,len, second,len, hdr[32:576])
    # i.e. AOSP v0 plus tags_addr, page_size, unused[2], name, cmdline.
    sha = hashlib.sha1()
    for p in ("kernel", "ramdisk", "second"):
        sha.update(parts[p])
        sha.update(struct.pack("<I", len(parts[p])))
    sha.update(bytes(hdr[32:576]))
    ident = sha.digest() + bytes(12)
    hdr[576:608] = ident
    # Rockchip extension seen in the stock images: u32 0x100 @0x26c, then
    # SHA256 over the same data @0x270.
    sha2 = hashlib.sha256()
    for p in ("kernel", "ramdisk", "second"):
        sha2.update(parts[p])
        sha2.update(struct.pack("<I", len(parts[p])))
    sha2.update(bytes(hdr[32:576]))
    hdr += bytes(0x290 - len(hdr))
    hdr[0x26c:0x270] = struct.pack("<I", 0x100)
    hdr[0x270:0x290] = sha2.digest()
    hdr = bytes(hdr)
    blob = hdr + bytes(pad(len(hdr), page))
    for p in ("kernel", "ramdisk", "second"):
        blob += parts[p] + bytes(pad(len(parts[p]), page))
    target = int(h.get("image_size", "0"))
    if target > len(blob):
        blob += bytes(target - len(blob))
    Path(img).write_bytes(blob)
    print(f"wrote {img}: {len(blob)} bytes, id={ident[:20].hex()}")


if __name__ == "__main__":
    {"unpack": unpack, "pack": pack}[sys.argv[1]](sys.argv[2], sys.argv[3])
