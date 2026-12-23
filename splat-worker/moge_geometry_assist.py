#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""OoOSplat-aligned MoGe-2 depth/normal assist for album COLMAP datasets.

Uses the bundled ooo-splat-inference worker + moge2-vitb-normal ONNX from an
OOOSplat install. Writes depths/ and normals/ next to images/ so OOOBrush can
enable --geometry-orientation (and we always keep --geometry-depth-distortion).

Does not require free-space / geometry-compute; those stay optional.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import uuid
from pathlib import Path


def hex_f64(x: float) -> str:
    return struct.pack(">d", float(x)).hex()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def read_colmap_cameras_images(txt_dir: Path):
    """Parse cameras.txt + images.txt (COLMAP TXT). Returns cam_by_id, image rows."""
    cameras = {}
    cam_path = txt_dir / "cameras.txt"
    for line in cam_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        cam_id = int(parts[0])
        model = parts[1]
        w, h = int(parts[2]), int(parts[3])
        params = [float(x) for x in parts[4:]]
        cameras[cam_id] = {"model": model, "width": w, "height": h, "params": params}

    images = []
    img_path = txt_dir / "images.txt"
    lines = img_path.read_text(encoding="utf-8", errors="replace").splitlines()
    i = 0
    while i < len(lines):
        line = lines[i].strip()
        i += 1
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        # IMAGE_ID QW QX QY QZ TX TY TZ CAMERA_ID NAME
        if len(parts) < 10:
            continue
        name = parts[9]
        cam_id = int(parts[8])
        images.append({"name": name, "camera_id": cam_id})
        # skip POINTS2D line
        if i < len(lines):
            i += 1
    return cameras, images


def pinhole_intrinsics(cam: dict) -> tuple[float, float, float, float, int, int]:
    model = cam["model"].upper()
    w, h = cam["width"], cam["height"]
    p = cam["params"]
    if model in ("PINHOLE", "OPENCV", "FULL_OPENCV"):
        fx, fy, cx, cy = p[0], p[1], p[2], p[3]
    elif model in ("SIMPLE_PINHOLE", "SIMPLE_RADIAL", "RADIAL", "SIMPLE_RADIAL_FISHEYE"):
        fx = fy = p[0]
        cx, cy = p[1], p[2]
    else:
        fx = fy = max(w, h) * 0.85
        cx, cy = w / 2.0, h / 2.0
    return fx, fy, cx, cy, w, h


def ensure_txt_model(colmap_exe: str, sparse0: Path, out_txt: Path) -> None:
    if (out_txt / "cameras.txt").is_file() and (out_txt / "images.txt").is_file():
        return
    out_txt.mkdir(parents=True, exist_ok=True)
    cmd = [
        colmap_exe,
        "model_converter",
        "--input_path",
        str(sparse0),
        "--output_path",
        str(out_txt),
        "--output_type",
        "TXT",
    ]
    subprocess.run(cmd, check=True)


def rewrite_cameras_pinhole(txt_dir: Path) -> None:
    """Approximate PINHOLE from SIMPLE_RADIAL etc. so OOOBrush geometry path accepts the model."""
    cam_path = txt_dir / "cameras.txt"
    out_lines = [
        "# Camera list with one line of data per camera:",
        "#   CAMERA_ID, MODEL, WIDTH, HEIGHT, PARAMS[]",
    ]
    for line in cam_path.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        parts = s.split()
        cam_id = int(parts[0])
        model = parts[1]
        w, h = int(parts[2]), int(parts[3])
        params = [float(x) for x in parts[4:]]
        cam = {"model": model, "width": w, "height": h, "params": params}
        fx, fy, cx, cy, w, h = pinhole_intrinsics(cam)
        out_lines.append(
            f"{cam_id} PINHOLE {w} {h} {fx:.9g} {fy:.9g} {cx:.9g} {cy:.9g}"
        )
    cam_path.write_text("\n".join(out_lines) + "\n", encoding="ascii")


def convert_bin(colmap_exe: str, txt_dir: Path, sparse0: Path) -> None:
    # Replace sparse0 bins in place via temp
    tmp = sparse0.parent / "_pinhole_bin"
    if tmp.exists():
        shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            colmap_exe,
            "model_converter",
            "--input_path",
            str(txt_dir),
            "--output_path",
            str(tmp),
            "--output_type",
            "BIN",
        ],
        check=True,
    )
    for name in ("cameras.bin", "images.bin", "points3D.bin"):
        src = tmp / name
        if src.is_file():
            shutil.copy2(src, sparse0 / name)
    shutil.rmtree(tmp, ignore_errors=True)


def build_request(
    *,
    images_dir: Path,
    cameras: dict,
    image_rows: list,
    max_views: int,
    model_id: str,
    resources_json: Path,
    output_root: Path,
    job_id: str,
) -> dict:
    # Prefer registered image order; subsample evenly if over budget
    rows = list(image_rows)
    if max_views > 0 and len(rows) > max_views:
        step = len(rows) / float(max_views)
        rows = [rows[int(i * step)] for i in range(max_views)]

    images_payload = []
    for row in rows:
        name = row["name"]
        img_path = images_dir / name
        if not img_path.is_file():
            # nested names
            cand = list(images_dir.rglob(Path(name).name))
            if not cand:
                continue
            img_path = cand[0]
            name = img_path.relative_to(images_dir).as_posix()
        cam = cameras.get(row["camera_id"])
        if not cam:
            continue
        fx, fy, cx, cy, w, h = pinhole_intrinsics(cam)
        images_payload.append(
            {
                "name": Path(name).name if "/" not in name and "\\" not in name else name.replace("\\", "/"),
                "sha256": sha256_file(img_path),
                "camera": {
                    "width": int(w),
                    "height": int(h),
                    "fx": hex_f64(fx),
                    "fy": hex_f64(fy),
                    "cx": hex_f64(cx),
                    "cy": hex_f64(cy),
                },
            }
        )

    if len(images_payload) < 3:
        raise RuntimeError(f"too few images for MoGe ({len(images_payload)})")

    res_sha = sha256_file(resources_json)
    # Prefer extended path form like OoOSplat on Windows
    res_manifest = str(resources_json)
    if os.name == "nt" and not res_manifest.startswith("\\\\?\\"):
        res_manifest = "\\\\?\\" + str(resources_json.resolve())

    return {
        "version": 1,
        "jobId": job_id,
        "device": {"kind": "cpu"},
        "modelId": model_id,
        "inputRoot": str(images_dir.resolve()),
        "outputRoot": str(output_root.resolve()).replace("\\", "/"),
        "resourceManifest": res_manifest,
        "resourceSha256": res_sha,
        "model": {
            "kind": "moge2",
            "parameters": {"images": images_payload, "normals": True},
        },
    }


def install_maps(
    *,
    request: dict,
    maps_root: Path,
    dataset_root: Path,
) -> int:
    depths = dataset_root / "depths"
    normals = dataset_root / "normals"
    if depths.exists():
        shutil.rmtree(depths, ignore_errors=True)
    if normals.exists():
        shutil.rmtree(normals, ignore_errors=True)
    depths.mkdir(parents=True, exist_ok=True)
    normals.mkdir(parents=True, exist_ok=True)

    installed = 0
    for item in request["model"]["parameters"]["images"]:
        identity = item["sha256"]
        src_dir = maps_root / identity
        depth_src = src_dir / "depth.png"
        normal_src = src_dir / "normal.png"
        if not depth_src.is_file() or not normal_src.is_file():
            continue
        stem = Path(item["name"]).stem + ".png"
        # preserve relative dirs if any
        rel = Path(item["name"])
        if len(rel.parts) > 1:
            (depths / rel.parent).mkdir(parents=True, exist_ok=True)
            (normals / rel.parent).mkdir(parents=True, exist_ok=True)
            depth_dst = depths / rel.parent / stem
            normal_dst = normals / rel.parent / stem
        else:
            depth_dst = depths / stem
            normal_dst = normals / stem
        shutil.copy2(depth_src, depth_dst)
        shutil.copy2(normal_src, normal_dst)
        installed += 1
    return installed


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, required=True, help="COLMAP dataset root (images/ + sparse/0)")
    ap.add_argument("--ooo-root", type=Path, default=Path(r"D:/OOOSplat"))
    ap.add_argument("--colmap", type=str, required=True)
    ap.add_argument("--max-views", type=int, default=240)
    ap.add_argument("--skip-pinhole-rewrite", action="store_true")
    args = ap.parse_args()

    dataset = args.dataset
    images_dir = dataset / "images"
    sparse0 = dataset / "sparse" / "0"
    if not images_dir.is_dir() or not (sparse0 / "cameras.bin").is_file():
        print(json.dumps({"ok": False, "error": "missing images/ or sparse/0/cameras.bin"}))
        return 2

    bundle = args.ooo_root / "engines" / "inference" / "bundle"
    worker = bundle / "runtime" / "ooo-splat-inference-webgpu.exe"
    resources = bundle / "resources.json"
    model_id = "moge2-vitb-normal"
    if not worker.is_file() or not resources.is_file():
        print(json.dumps({"ok": False, "error": "OOOSplat MoGe worker/resources missing", "worker": str(worker)}))
        return 3

    work = dataset.parent / "geometry-inference"
    if work.exists():
        shutil.rmtree(work, ignore_errors=True)
    maps = work / "maps"
    maps.mkdir(parents=True, exist_ok=True)
    txt_dir = work / "sparse_txt"
    ensure_txt_model(args.colmap, sparse0, txt_dir)
    cameras, image_rows = read_colmap_cameras_images(txt_dir)
    if not image_rows:
        print(json.dumps({"ok": False, "error": "no registered images in sparse model"}))
        return 4

    job_id = str(uuid.uuid4())
    request = build_request(
        images_dir=images_dir,
        cameras=cameras,
        image_rows=image_rows,
        max_views=args.max_views,
        model_id=model_id,
        resources_json=resources,
        output_root=maps,
        job_id=job_id,
    )
    req_path = work / f"request-{job_id}.json"
    req_path.write_text(json.dumps(request, ensure_ascii=False), encoding="utf-8")
    print(f"[moge] request views={len(request['model']['parameters']['images'])} -> {req_path}", flush=True)

    # Worker loads onnxruntime DLLs from its directory
    env = os.environ.copy()
    runtime_dir = str((bundle / "runtime").resolve())
    env["PATH"] = runtime_dir + os.pathsep + env.get("PATH", "")

    proc = subprocess.run(
        [str(worker), "--request", str(req_path)],
        cwd=runtime_dir,
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    (work / "inference_stdout.log").write_text(proc.stdout or "", encoding="utf-8")
    (work / "inference_stderr.log").write_text(proc.stderr or "", encoding="utf-8")
    if proc.returncode != 0:
        print(
            json.dumps(
                {
                    "ok": False,
                    "error": f"inference exit {proc.returncode}",
                    "stderr_tail": (proc.stderr or "")[-800:],
                }
            )
        )
        return 5

    installed = install_maps(request=request, maps_root=maps, dataset_root=dataset)
    if installed < 3:
        print(json.dumps({"ok": False, "error": f"installed maps too few: {installed}"}))
        return 6

    if not args.skip_pinhole_rewrite:
        try:
            rewrite_cameras_pinhole(txt_dir)
            convert_bin(args.colmap, txt_dir, sparse0)
            print("[moge] rewrote sparse cameras to PINHOLE for geometry training", flush=True)
        except Exception as ex:
            print(f"[moge] WARN pinhole rewrite failed: {ex}", flush=True)

    result = {
        "ok": True,
        "installed": installed,
        "requested": len(request["model"]["parameters"]["images"]),
        "registered": len(image_rows),
        "jobId": job_id,
        "depths": str(dataset / "depths"),
        "normals": str(dataset / "normals"),
    }
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
