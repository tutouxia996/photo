"""
邮票检测服务：YOLO-World 开放词汇检票 + OpenCV 几何过滤/倾角估计。
模型不可用或空检时回退经典分割。
"""

from __future__ import annotations

import io
import logging
import os
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from PIL import Image, ImageOps

from crop_refine import crop_all_regions

logger = logging.getLogger("stamp-detect")
logging.basicConfig(level=logging.INFO)

app = FastAPI(title="stamp-detect", version="1.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

_model = None
_model_error: str | None = None
PROMPT_CLASSES = ["postage stamp", "stamp", "philatelic stamp"]
WEIGHT_NAME = "yolov8s-world.pt"
FORCE_YOLO = os.environ.get("STAMP_DETECT_FORCE_YOLO", "").strip() in ("1", "true", "True")
SKIP_YOLO = os.environ.get("STAMP_DETECT_SKIP_YOLO", "1").strip() in ("1", "true", "True")


def _weight_path() -> Path | None:
    here = Path(__file__).resolve().parent / WEIGHT_NAME
    if here.is_file():
        return here
    cwd = Path.cwd() / WEIGHT_NAME
    if cwd.is_file():
        return cwd
    return None


def get_model():
    global _model, _model_error
    if _model is not None:
        return _model
    if _model_error:
        return None
    if SKIP_YOLO and not FORCE_YOLO:
        _model_error = "STAMP_DETECT_SKIP_YOLO=1; classical only"
        logger.info(_model_error)
        return None
    weight = _weight_path()
    if weight is None and not FORCE_YOLO:
        _model_error = f"{WEIGHT_NAME} not found locally; classical only (set STAMP_DETECT_FORCE_YOLO=1 to download)"
        logger.info(_model_error)
        return None
    try:
        from ultralytics import YOLOWorld

        model = YOLOWorld(str(weight) if weight else WEIGHT_NAME)
        model.set_classes(PROMPT_CLASSES)
        _model = model
        logger.info("YOLO-World loaded: %s classes=%s", weight or WEIGHT_NAME, PROMPT_CLASSES)
        return _model
    except Exception as e:
        _model_error = str(e)
        logger.warning("YOLO-World unavailable, classical fallback only: %s", e)
        return None


def read_image(data: bytes) -> np.ndarray:
    # 手机横拍常带 EXIF Orientation；不转正会把竖票裁成横着的侧躺图
    im = Image.open(io.BytesIO(data))
    im = ImageOps.exif_transpose(im)
    return np.asarray(im.convert("RGB"))


def top_edge_angle(box: np.ndarray) -> float:
    top = sorted(sorted(box.tolist(), key=lambda p: p[1])[:2], key=lambda p: p[0])
    return float(np.rad2deg(np.arctan2(top[1][1] - top[0][1], top[1][0] - top[0][0])))


def _hough_edge_angle(gray: np.ndarray) -> float | None:
    """用霍夫直线估主导倾角（接近水平的长边）。"""
    blur = cv2.GaussianBlur(gray, (3, 3), 0)
    edges = cv2.Canny(blur, 50, 140)
    h, w = gray.shape[:2]
    min_len = max(24, int(0.35 * min(w, h)))
    lines = cv2.HoughLinesP(
        edges, 1, np.pi / 180, threshold=40, minLineLength=min_len, maxLineGap=8
    )
    if lines is None:
        return None
    votes: list[tuple[float, float]] = []
    for line in lines.reshape(-1, 4):
        x1, y1, x2, y2 = map(float, line)
        ang = float(np.rad2deg(np.arctan2(y2 - y1, x2 - x1)))
        # 折到 [-45, 45]
        while ang > 45:
            ang -= 90
        while ang < -45:
            ang += 90
        length = float(np.hypot(x2 - x1, y2 - y1))
        if abs(ang) > 28:
            continue
        votes.append((ang, length))
    if not votes:
        return None
    # 长度加权中位数
    votes.sort(key=lambda t: t[0])
    total = sum(v[1] for v in votes)
    acc = 0.0
    for ang, length in votes:
        acc += length
        if acc >= total * 0.5:
            return float(ang)
    return float(votes[len(votes) // 2][0])


def estimate_angle_in_roi(bgr: np.ndarray, x1: int, y1: int, x2: int, y2: int) -> float:
    """在检测框内估票面倾角（度，图像坐标）。"""
    h, w = bgr.shape[:2]
    pad = int(0.04 * max(x2 - x1, y2 - y1))
    xa, ya = max(0, x1 - pad), max(0, y1 - pad)
    xb, yb = min(w, x2 + pad), min(h, y2 + pad)
    roi = bgr[ya:yb, xa:xb]
    if roi.size < 100:
        return 0.0
    gray = cv2.cvtColor(roi, cv2.COLOR_BGR2GRAY)
    hough = _hough_edge_angle(gray)
    blur = cv2.GaussianBlur(gray, (5, 5), 0)
    edges = cv2.Canny(blur, 40, 120)
    edges = cv2.dilate(edges, np.ones((3, 3), np.uint8), iterations=1)
    cnts, _ = cv2.findContours(edges, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
    best = None
    rh, rw = roi.shape[:2]
    for c in cnts:
        area = cv2.contourArea(c)
        if area < 0.08 * rw * rh or area > 0.98 * rw * rh:
            continue
        rect = cv2.minAreaRect(c)
        bw, bh = rect[1]
        if min(bw, bh) < 8:
            continue
        sol = area / max(1.0, bw * bh)
        aspect = max(bw, bh) / max(1e-6, min(bw, bh))
        if sol < 0.55 or aspect > 3.8:
            continue
        score = sol * np.sqrt(area)
        if best is None or score > best[0]:
            best = (score, cv2.boxPoints(rect))
    obb_ang = None
    if best is not None:
        obb_ang = top_edge_angle(best[1])
    else:
        hsv = cv2.cvtColor(roi, cv2.COLOR_BGR2HSV)
        chroma = hsv[:, :, 1]
        y = gray.astype(np.float32)
        mask = ((chroma > 28) | ((y > 110) & (y < 230))).astype(np.uint8) * 255
        mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, np.ones((7, 7), np.uint8))
        cnts, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        if cnts:
            c = max(cnts, key=cv2.contourArea)
            rect = cv2.minAreaRect(c)
            obb_ang = top_edge_angle(cv2.boxPoints(rect))
    # 霍夫与 OBB 接近时偏霍夫（对细倾角更稳）
    if hough is not None and obb_ang is not None:
        if abs(hough - obb_ang) < 6:
            return float(hough)
        return float(obb_ang if abs(obb_ang) > abs(hough) else hough)
    if hough is not None:
        return float(hough)
    return float(obb_ang or 0.0)


def stamp_like(x1: float, y1: float, x2: float, y2: float, img_w: int, img_h: int) -> bool:
    bw = max(1.0, x2 - x1)
    bh = max(1.0, y2 - y1)
    cover = (bw * bh) / max(1, img_w * img_h)
    aspect = max(bw, bh) / min(bw, bh)
    # 竖长纪念票常见 2.2～3.5，上限放宽避免青花瓷长票被滤掉
    return 0.008 <= cover <= 0.45 and 0.45 <= aspect <= 3.8


def sort_reading_order(regions: list[dict[str, Any]]) -> list[dict[str, Any]]:
    if not regions:
        return regions
    heights = [r["y2"] - r["y1"] for r in regions]
    row_tol = max(12.0, float(np.median(heights)) * 0.35)

    def key(r: dict[str, Any]):
        cy = (r["y1"] + r["y2"]) * 0.5
        cx = (r["x1"] + r["x2"]) * 0.5
        return (round(cy / row_tol), cx)

    return sorted(regions, key=key)


def nms_xyxy(regions: list[dict[str, Any]], iou_thr: float = 0.45) -> list[dict[str, Any]]:
    if len(regions) <= 1:
        return regions
    boxes = np.array([[r["x1"], r["y1"], r["x2"], r["y2"]] for r in regions], dtype=np.float32)
    scores = np.array([r["score"] for r in regions], dtype=np.float32)
    order = scores.argsort()[::-1]
    keep: list[int] = []
    while order.size > 0:
        i = int(order[0])
        keep.append(i)
        if order.size == 1:
            break
        rest = order[1:]
        xx1 = np.maximum(boxes[i, 0], boxes[rest, 0])
        yy1 = np.maximum(boxes[i, 1], boxes[rest, 1])
        xx2 = np.minimum(boxes[i, 2], boxes[rest, 2])
        yy2 = np.minimum(boxes[i, 3], boxes[rest, 3])
        inter = np.maximum(0, xx2 - xx1) * np.maximum(0, yy2 - yy1)
        area_i = (boxes[i, 2] - boxes[i, 0]) * (boxes[i, 3] - boxes[i, 1])
        area_r = (boxes[rest, 2] - boxes[rest, 0]) * (boxes[rest, 3] - boxes[rest, 1])
        iou = inter / np.maximum(1e-6, area_i + area_r - inter)
        order = rest[iou < iou_thr]
    return [regions[i] for i in keep]


def detect_yolo_world(rgb: np.ndarray) -> list[dict[str, Any]]:
    model = get_model()
    if model is None:
        return []
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    h, w = rgb.shape[:2]
    results = model.predict(bgr, conf=0.15, iou=0.5, verbose=False)
    regions: list[dict[str, Any]] = []
    if not results:
        return regions
    r0 = results[0]
    if r0.boxes is None or len(r0.boxes) == 0:
        return regions
    xyxy = r0.boxes.xyxy.cpu().numpy()
    confs = r0.boxes.conf.cpu().numpy()
    for box, score in zip(xyxy, confs):
        x1, y1, x2, y2 = map(float, box)
        if not stamp_like(x1, y1, x2, y2, w, h):
            continue
        angle = estimate_angle_in_roi(bgr, int(x1), int(y1), int(x2), int(y2))
        regions.append(
            {
                "x1": x1,
                "y1": y1,
                "x2": x2,
                "y2": y2,
                "score": float(score),
                "angleDeg": angle,
            }
        )
    return sort_reading_order(nms_xyxy(regions))


def _components_from_mask(mask: np.ndarray) -> list[np.ndarray]:
    cnts, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    return cnts


def detect_classical(rgb: np.ndarray) -> list[dict[str, Any]]:
    """深色底亮岛 / 彩色图稿斑块 / 单枚主体岛。"""
    h, w = rgb.shape[:2]
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    # 分析尺度
    max_side = 960
    scale = min(1.0, max_side / max(w, h))
    aw, ah = max(32, int(round(w * scale))), max(32, int(round(h * scale)))
    small = cv2.resize(rgb, (aw, ah), interpolation=cv2.INTER_AREA)
    r, g, b = small[:, :, 0].astype(np.float32), small[:, :, 1].astype(np.float32), small[:, :, 2].astype(np.float32)
    luma = 0.299 * r + 0.587 * g + 0.114 * b
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
    dark_frac = float(np.mean(luma < 55))

    def to_regions(cnts, cover_lo, cover_hi, sol_lo, aspect_hi, score_base: float) -> list[dict[str, Any]]:
        cands = []
        for c in cnts:
            area = cv2.contourArea(c)
            rect = cv2.minAreaRect(c)
            rw, rh = rect[1]
            if min(rw, rh) < 8:
                continue
            sol = area / max(1.0, rw * rh)
            cover = area / (aw * ah)
            aspect = max(rw, rh) / max(1e-6, min(rw, rh))
            if not (cover_lo <= cover <= cover_hi and sol >= sol_lo and aspect <= aspect_hi):
                continue
            box = cv2.boxPoints(rect)
            # 映射回原图 AABB（外接）
            box_full = box / scale
            xs, ys = box_full[:, 0], box_full[:, 1]
            x1, x2 = float(xs.min()), float(xs.max())
            y1, y2 = float(ys.min()), float(ys.max())
            # 微扩够齿孔即可；过大易吃进邻票
            bw, bh = x2 - x1, y2 - y1
            x1 = max(0, x1 - bw * 0.008)
            y1 = max(0, y1 - bh * 0.008)
            x2 = min(w - 1, x2 + bw * 0.008)
            y2 = min(h - 1, y2 + bh * 0.008)
            ang = top_edge_angle(box)
            cands.append(
                {
                    "x1": x1,
                    "y1": y1,
                    "x2": x2,
                    "y2": y2,
                    "score": float(score_base * sol),
                    "angleDeg": ang,
                    "_area": area,
                }
            )
        if len(cands) >= 2:
            areas = np.array([c["_area"] for c in cands])
            med = float(np.median(areas))
            cands = [c for c in cands if 0.45 * med <= c["_area"] <= 2.2 * med]
        for c in cands:
            c.pop("_area", None)
        return sort_reading_order(nms_xyxy(cands))

    # A 深色底：亮色票纸岛（单枚特写可占画面大半，禁止落到彩色人物剪影）
    if dark_frac > 0.18:
        paper = ((luma > 55) & (luma < 250)).astype(np.uint8) * 255
        k = cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5))
        mask = cv2.morphologyEx(paper, cv2.MORPH_CLOSE, k)
        mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, k)
        # aspect 放宽到 3.8：竖长票（如青花瓷）约 2.1～3.0
        # cover 放宽：多枚占比小，特写单枚可到 0.88
        regions = to_regions(_components_from_mask(mask), 0.012, 0.88, 0.55, 3.8, 0.9)
        if regions:
            return regions
        # 过滤过严时取最大亮岛
        cnts = _components_from_mask(mask)
        best_c = None
        best_area = 0.0
        for c in cnts:
            area = float(cv2.contourArea(c))
            if area > best_area:
                best_area = area
                best_c = c
        if best_c is not None and best_area / (aw * ah) >= 0.05:
            regions = to_regions([best_c], 0.05, 0.95, 0.45, 4.0, 0.85)
            if regions:
                return regions

    # B 彩色图稿：仅浅底护邮袋；黑底已在 A 处理
    if dark_frac <= 0.18:
        art = (chroma > 30).astype(np.uint8) * 255
        mask = cv2.morphologyEx(art, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (11, 11)))
        mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5)))
        paper = ((luma > 150) & (chroma < 40)).astype(np.uint8) * 255
        grow = mask.copy()
        for _ in range(14):
            dil = cv2.dilate(grow, np.ones((3, 3), np.uint8))
            grow = np.where((dil > 0) & ((grow > 0) | (paper > 0)), 255, 0).astype(np.uint8)
        regions = to_regions(_components_from_mask(grow), 0.012, 0.45, 0.5, 3.5, 0.8)
        if regions:
            return regions

    # C 单枚岛（仅浅底，避免黑底锁到人物中灰剪影）
    if dark_frac <= 0.18:
        mid = ((luma > 110) & (luma < 220)).astype(np.uint8) * 255
        mask = cv2.morphologyEx(mid, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_RECT, (7, 7)))
        mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5)))
        ff = mask.copy()
        flood_mask = np.zeros((ah + 2, aw + 2), np.uint8)
        for x in range(aw):
            if ff[0, x]:
                cv2.floodFill(ff, flood_mask, (x, 0), 0)
            if ff[ah - 1, x]:
                cv2.floodFill(ff, flood_mask, (x, ah - 1), 0)
        for y in range(ah):
            if ff[y, 0]:
                cv2.floodFill(ff, flood_mask, (0, y), 0)
            if ff[y, aw - 1]:
                cv2.floodFill(ff, flood_mask, (aw - 1, y), 0)
        regions = to_regions(_components_from_mask(ff), 0.06, 0.78, 0.55, 3.8, 0.7)
        if regions:
            # 精修角度
            r0 = regions[0]
            r0["angleDeg"] = estimate_angle_in_roi(
                bgr, int(r0["x1"]), int(r0["y1"]), int(r0["x2"]), int(r0["y2"])
            )
            return [r0]
    return []


def merge_prefer_better(world: list[dict], classical: list[dict]) -> tuple[list[dict], str]:
    if len(world) >= 2:
        return world, "yolo-world"
    if len(classical) > len(world):
        return classical, "classical" if not world else "classical+fallback"
    if world:
        return world, "yolo-world"
    return classical, "classical"


@app.get("/health")
def health():
    return {
        "ok": True,
        "yoloWorld": _model is not None,
        "yoloError": _model_error,
        "note": "YOLO loads lazily on first /detect; classical CV always available",
    }


def _is_black_bg(rgb: np.ndarray) -> bool:
    r = rgb[:, :, 0].astype(np.float32)
    g = rgb[:, :, 1].astype(np.float32)
    b = rgb[:, :, 2].astype(np.float32)
    luma = 0.299 * r + 0.587 * g + 0.114 * b
    h, w = luma.shape[:2]
    border = np.concatenate([luma[0, :], luma[-1, :], luma[:, 0], luma[:, -1]])
    return float(np.mean(luma < 55)) > 0.18 or float(np.median(border)) < 55


@app.post("/detect")
async def detect(file: UploadFile = File(...)):
    raw = await file.read()
    if not raw:
        raise HTTPException(400, "empty file")
    try:
        rgb = read_image(raw)
    except Exception as e:
        raise HTTPException(400, f"invalid image: {e}") from e
    h, w = rgb.shape[:2]
    black_bg = _is_black_bg(rgb)

    # 一图可多票：YOLO + 经典分割竞选，保留全部框
    world = detect_yolo_world(rgb)
    classical = detect_classical(rgb)
    regions, engine = merge_prefer_better(world, classical)

    # 黑底但未检出：整图回退单枚，仍走齿孔抠图
    if not regions and black_bg:
        margin_x = max(2, int(0.01 * w))
        margin_y = max(2, int(0.01 * h))
        regions = [
            {
                "x1": float(margin_x),
                "y1": float(margin_y),
                "x2": float(w - 1 - margin_x),
                "y2": float(h - 1 - margin_y),
                "score": 0.4,
                "angleDeg": 0.0,
            }
        ]
        engine = "black-bg-fallback"

    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    for r in regions:
        refined = estimate_angle_in_roi(
            bgr, int(r["x1"]), int(r["y1"]), int(r["x2"]), int(r["y2"])
        )
        prev = float(r.get("angleDeg") or 0)
        if abs(refined) >= 0.2 or abs(prev) < 0.2:
            r["angleDeg"] = refined
        else:
            r["angleDeg"] = prev

    crops = crop_all_regions(rgb, regions) if regions else []
    return {
        "width": w,
        "height": h,
        "engine": engine,
        "blackBg": black_bg,
        "regions": regions,
        "crops": crops,
    }
