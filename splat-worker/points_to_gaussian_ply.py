#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Convert a colored point-cloud PLY (VGGT final_map.ply) into a minimal
Gaussian-splat ASCII PLY so the album SplatPlyViewer can load it.

Does not modify the source file. Caps vertex count for viewer performance.
"""

from __future__ import annotations

import argparse
import math
import struct
import sys
from pathlib import Path


def read_xyzrgb(path: Path, max_points: int):
    raw = path.read_bytes()
    # Try ASCII first
    head = raw[:4096]
    if b"format ascii" in head or b"format ASCII" in head:
        text = raw.decode("utf-8", errors="replace")
        lines = text.splitlines()
        props = []
        n = 0
        i = 0
        while i < len(lines):
            ln = lines[i].strip()
            i += 1
            if ln.startswith("element vertex"):
                n = int(ln.split()[-1])
            elif ln.startswith("property"):
                props.append(ln.split()[-1])
            elif ln == "end_header":
                break
        idx = {name: j for j, name in enumerate(props)}
        need = ["x", "y", "z"]
        for k in need:
            if k not in idx:
                raise RuntimeError(f"missing property {k}")
        stride = max(1, n // max_points) if n > max_points else 1
        out = []
        vi = 0
        while i < len(lines) and len(out) < max_points:
            parts = lines[i].split()
            i += 1
            if len(parts) < len(props):
                continue
            if vi % stride != 0:
                vi += 1
                continue
            vi += 1
            x = float(parts[idx["x"]])
            y = float(parts[idx["y"]])
            z = float(parts[idx["z"]])
            r = g = b = 180
            if "red" in idx:
                r = int(float(parts[idx["red"]]))
            if "green" in idx:
                g = int(float(parts[idx["green"]]))
            if "blue" in idx:
                b = int(float(parts[idx["blue"]]))
            elif "r" in idx:
                r = int(float(parts[idx["r"]]))
                g = int(float(parts[idx.get("g", idx["r"])]))
                b = int(float(parts[idx.get("b", idx["r"])]))
            out.append((x, y, z, r, g, b))
        return out

    # Binary little endian
    if b"format binary_little_endian" not in head and b"format binary_big_endian" not in head:
        raise RuntimeError("unsupported PLY format")
    be = b"format binary_big_endian" in head
    endian = ">" if be else "<"
    # parse header from text portion
    header_end = raw.find(b"end_header")
    if header_end < 0:
        raise RuntimeError("no end_header")
    header = raw[: header_end].decode("ascii", errors="replace")
    body = raw[header_end + len(b"end_header") :]
    if body.startswith(b"\n"):
        body = body[1:]
    elif body.startswith(b"\r\n"):
        body = body[2:]
    props = []
    n = 0
    for ln in header.splitlines():
        ln = ln.strip()
        if ln.startswith("element vertex"):
            n = int(ln.split()[-1])
        elif ln.startswith("property"):
            parts = ln.split()
            # property <type> <name>
            props.append((parts[1], parts[2]))
    type_map = {
        "float": "f",
        "float32": "f",
        "double": "d",
        "float64": "d",
        "uchar": "B",
        "uint8": "B",
        "char": "b",
        "int": "i",
        "int32": "i",
        "uint": "I",
        "uint32": "I",
        "short": "h",
        "ushort": "H",
    }
    fmt = endian + "".join(type_map.get(t, "f") for t, _ in props)
    size = struct.calcsize(fmt)
    names = [p[1] for p in props]
    idx = {name: j for j, name in enumerate(names)}
    stride = max(1, n // max_points) if n > max_points else 1
    out = []
    for vi in range(n):
        off = vi * size
        if off + size > len(body):
            break
        if vi % stride != 0:
            continue
        vals = struct.unpack_from(fmt, body, off)
        x, y, z = float(vals[idx["x"]]), float(vals[idx["y"]]), float(vals[idx["z"]])
        r = g = b = 180
        if "red" in idx:
            r = int(vals[idx["red"]])
            g = int(vals[idx["green"]])
            b = int(vals[idx["blue"]])
        out.append((x, y, z, r, g, b))
        if len(out) >= max_points:
            break
    return out


def write_gaussian(path: Path, pts):
    shc = 0.28209479177387814
    log_s = math.log(0.025)
    lines = [
        "ply",
        "format ascii 1.0",
        f"element vertex {len(pts)}",
        "property float x",
        "property float y",
        "property float z",
        "property float nx",
        "property float ny",
        "property float nz",
        "property float f_dc_0",
        "property float f_dc_1",
        "property float f_dc_2",
        "property float opacity",
        "property float scale_0",
        "property float scale_1",
        "property float scale_2",
        "property float rot_0",
        "property float rot_1",
        "property float rot_2",
        "property float rot_3",
        "end_header",
    ]
    for x, y, z, r, g, b in pts:
        fd0 = ((r / 255.0) - 0.5) / shc
        fd1 = ((g / 255.0) - 0.5) / shc
        fd2 = ((b / 255.0) - 0.5) / shc
        lines.append(
            f"{x:.6f} {y:.6f} {z:.6f} 0 0 0 {fd0:.6f} {fd1:.6f} {fd2:.6f} 0 "
            f"{log_s:.6f} {log_s:.6f} {log_s:.6f} 1 0 0 0"
        )
    path.write_text("\n".join(lines) + "\n", encoding="ascii")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", type=Path, required=True)
    ap.add_argument("--output", type=Path, required=True)
    ap.add_argument("--max-points", type=int, default=400000)
    args = ap.parse_args()
    if not args.input.is_file():
        print(f"missing input: {args.input}", file=sys.stderr)
        return 2
    pts = read_xyzrgb(args.input, args.max_points)
    if len(pts) < 8:
        print(f"too few points: {len(pts)}", file=sys.stderr)
        return 3
    args.output.parent.mkdir(parents=True, exist_ok=True)
    write_gaussian(args.output, pts)
    print(f'{{"ok": true, "points": {len(pts)}, "output": "{str(args.output).replace(chr(92), "/")}"}}')
    return 0


if __name__ == "__main__":
    sys.exit(main())
