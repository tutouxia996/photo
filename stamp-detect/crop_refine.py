"""OpenCV 票面精修：minAreaRect 透视拉正 + 贴齿孔裁切。"""
from __future__ import annotations

import base64
from typing import Any

import cv2
import numpy as np


def _encode_jpeg(rgb: np.ndarray, quality: int = 93) -> str:
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    ok, buf = cv2.imencode(".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if not ok:
        raise RuntimeError("jpeg encode failed")
    return base64.b64encode(buf.tobytes()).decode("ascii")


def _encode_png_gray(mask: np.ndarray) -> str:
    ok, buf = cv2.imencode(".png", mask)
    if not ok:
        raise RuntimeError("mask png encode failed")
    return base64.b64encode(buf.tobytes()).decode("ascii")


def _encode_png_rgba(rgb: np.ndarray, alpha: np.ndarray) -> str:
    if alpha.ndim != 2:
        raise ValueError("alpha must be HxW")
    if rgb.shape[:2] != alpha.shape[:2]:
        raise ValueError("rgb/alpha size mismatch")
    rgba = np.dstack([rgb.astype(np.uint8), alpha.astype(np.uint8)])
    bgra = cv2.cvtColor(rgba, cv2.COLOR_RGBA2BGRA)
    ok, buf = cv2.imencode(".png", bgra)
    if not ok:
        raise RuntimeError("rgba png encode failed")
    return base64.b64encode(buf.tobytes()).decode("ascii")


def _fill_mask_holes(mask: np.ndarray, border_guard: int = 0) -> np.ndarray:
    """
    填充票面内部孔洞（深色图稿不能变透明）。
    border_guard>0 时：靠近外轮廓的孔不填 —— 避免把齿孔谷当成内部孔洞封死。
    """
    bin_m = (mask > 0).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(bin_m, connectivity=8)
    if n <= 1:
        return (mask > 0).astype(np.uint8) * 255
    largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    keep = (labels == largest).astype(np.uint8) * 255
    h, w = keep.shape[:2]
    flood = keep.copy()
    ff = np.zeros((h + 2, w + 2), np.uint8)
    seeded = False
    for y, x in [(0, 0), (0, w - 1), (h - 1, 0), (h - 1, w - 1)]:
        if flood[y, x] == 0:
            cv2.floodFill(flood, ff, (x, y), 128)
            seeded = True
            break
    if not seeded:
        for y in range(h):
            if flood[y, 0] == 0:
                cv2.floodFill(flood, ff, (0, y), 128)
                seeded = True
                break
            if flood[y, w - 1] == 0:
                cv2.floodFill(flood, ff, (w - 1, y), 128)
                seeded = True
                break
    if not seeded:
        return keep

    holes = (flood == 0).astype(np.uint8) * 255
    if border_guard > 0 and np.any(holes):
        # 距「外部背景」太近的孔 = 齿孔谷/外缘缺口，不填
        exterior = (flood == 128).astype(np.uint8) * 255
        dist_ext = cv2.distanceTransform(255 - exterior, cv2.DIST_L2, 3)
        hn, hlabels, hstats, _ = cv2.connectedComponentsWithStats(holes, connectivity=8)
        fillable = np.zeros_like(holes)
        for i in range(1, hn):
            ys, xs = np.where(hlabels == i)
            if len(xs) == 0:
                continue
            # 孔整体深入票面内部才填
            if float(np.min(dist_ext[ys, xs])) >= float(border_guard):
                fillable[hlabels == i] = 255
        keep[fillable > 0] = 255
    else:
        keep[holes > 0] = 255
    return keep


def _tooth_depth_stats(mask: np.ndarray) -> tuple[float, float, list[tuple[int, int, float]]]:
    """
    用凸包缺陷估计齿孔深度。
    返回 (平均深度, 偏深分位深度, [(fx,fy,depth), ...])。
    """
    bin_m = (mask > 0).astype(np.uint8) * 255
    cnt = _largest_contour(bin_m)
    if cnt is None or len(cnt) < 8:
        return 0.0, 0.0, []
    hull = cv2.convexHull(cnt, returnPoints=False)
    if hull is None or len(hull) < 3:
        return 0.0, 0.0, []
    try:
        defects = cv2.convexityDefects(cnt, hull)
    except cv2.error:
        return 0.0, 0.0, []
    if defects is None:
        return 0.0, 0.0, []
    peri = float(cv2.arcLength(cnt, True))
    min_d = max(2.0, 0.004 * peri)
    depths: list[float] = []
    pts: list[tuple[int, int, float]] = []
    for item in defects.reshape(-1, 4):
        f = int(item[2])
        depth = float(item[3]) / 256.0
        if depth < min_d or f < 0 or f >= len(cnt):
            continue
        fx, fy = int(cnt[f][0][0]), int(cnt[f][0][1])
        depths.append(depth)
        pts.append((fx, fy, depth))
    if not depths:
        return 0.0, 0.0, []
    avg = float(np.mean(depths))
    deep = float(np.percentile(depths, 75))
    return avg, deep, pts


def _is_stamp_content(luma: np.ndarray, chroma: np.ndarray, bg_l: float, hard: float) -> np.ndarray:
    """票纸或有色彩的图稿（猫毛/印刷色）——保护区外也不得当黑底抠掉。"""
    paper = (luma > hard) & (luma < 252)
    tinted = chroma >= 16.0
    # 暗色猫毛：彩度阈值略降，避免齿缘褐毛被当灰边
    dark_art = (luma > bg_l + 8.0) & (chroma >= 10.0)
    return paper | tinted | dark_art


def _is_rim_keep_content(luma: np.ndarray, chroma: np.ndarray, bg_l: float, hard: float) -> np.ndarray:
    """
    齿缘最外圈「可保留」判定：必须是够亮的票纸或明显彩墨/暗色图稿。
    中灰抗锯齿边（黑底+白纸混合）不算内容，应抠掉。
    """
    bright_paper = (luma >= max(hard + 40.0, 125.0)) & (luma < 252)
    tinted = chroma >= 18.0
    dark_art = (luma > bg_l + 14.0) & (chroma >= 14.0)
    return bright_paper | tinted | dark_art


def _is_aa_gray_fringe(luma: np.ndarray, chroma: np.ndarray, hard: float) -> np.ndarray:
    """黑底与白纸混合的中灰晕边（含抬亮后的深灰边）。"""
    lo = max(hard - 14.0, 28.0)
    hi = max(hard + 70.0, 140.0)
    return (luma >= lo) & (luma < hi) & (chroma < 24.0)


def _is_photo_black_bg(
    luma: np.ndarray, chroma: np.ndarray, bg_l: float, hard: float, loose: bool = False
) -> np.ndarray:
    """仅识别拍摄黑底残边（低亮+低彩），避免误伤暗色猫毛。"""
    if loose:
        # 外圈剥离用：抬高阈值，清掉齿孔外抬亮/压缩后的黑边
        thr = min(max(bg_l + 42.0, 64.0), hard + 28.0)
        return (luma <= thr) & (chroma < 30.0)
    thr = min(max(bg_l + 26.0, 48.0), hard + 10.0)
    return (luma <= thr) & (chroma < 24.0)


def _drop_dark_outside_specks(
    alpha: np.ndarray, luma: np.ndarray, chroma: np.ndarray, bg_l: float, hard: float
) -> np.ndarray:
    """丢掉主票外的暗色碎岛（齿孔外侧没抠干净的黑点）。"""
    bin_m = (alpha > 0).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(bin_m, connectivity=8)
    if n <= 2:
        return (bin_m * 255).astype(np.uint8)
    largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    main_area = float(stats[largest, cv2.CC_STAT_AREA])
    out = (labels == largest).astype(np.uint8) * 255
    for i in range(1, n):
        if i == largest:
            continue
        area = float(stats[i, cv2.CC_STAT_AREA])
        ys, xs = np.where(labels == i)
        mean_l = float(np.mean(luma[ys, xs])) if len(xs) else 0.0
        mean_c = float(np.mean(chroma[ys, xs])) if len(xs) else 0.0
        # 小碎块 / 整体偏黑灰 → 丢掉
        if area < 0.02 * main_area or area < 120:
            continue
        if mean_l < max(hard + 10.0, 70.0) and mean_c < 28.0:
            continue
        if area >= 0.08 * main_area:
            out[labels == i] = 255
    return out


def _tooth_safe_core(mask: np.ndarray) -> tuple[np.ndarray, float]:
    """
    按齿孔平均深度内缩，得到内容保护区。
    偏保守：多用平均深、少用最深，避免把近缘图稿（猫尾）留在齿带里被误抠。
    """
    bin_m = (mask > 0).astype(np.uint8) * 255
    h, w = bin_m.shape[:2]
    avg_d, deep_d, _ = _tooth_depth_stats(bin_m)
    if avg_d <= 0.5:
        inset = max(2, int(round(0.012 * min(h, w))))
    else:
        inset = int(round(0.85 * avg_d + 0.15 * deep_d))
        inset = int(np.clip(inset, 2, max(3, int(0.045 * min(h, w)))))
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (inset * 2 + 1, inset * 2 + 1))
    core = cv2.erode(bin_m, k, iterations=1)
    if float(np.mean(core > 0)) < 0.03:
        k2 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
        core = cv2.erode(bin_m, k2, iterations=1)
    return core, float(inset)


def _lock_core_opaque(alpha: np.ndarray, core: np.ndarray | None) -> np.ndarray:
    """保护区严禁抠：像素强制不透明。"""
    if core is None or not np.any(core):
        return alpha
    out = alpha.copy()
    out[core > 0] = 255
    return out


def _carve_tooth_valleys_outside_core(
    mask: np.ndarray,
    core: np.ndarray,
    min_depth: float | None = None,
    luma: np.ndarray | None = None,
    chroma: np.ndarray | None = None,
    bg_l: float = 0.0,
    hard: float = 48.0,
) -> np.ndarray:
    """只在保护区外挖齿谷；圆斑不得侵入保护区，也不得抠掉票纸/图稿。"""
    bin_m = (mask > 0).astype(np.uint8) * 255
    avg_d, deep_d, pts = _tooth_depth_stats(bin_m)
    if not pts:
        return _lock_core_opaque(bin_m, core)
    if min_depth is None:
        min_depth = max(2.0, 0.4 * avg_d if avg_d > 0 else 2.5)
    out = bin_m.copy()
    peri = float(np.hypot(*bin_m.shape[:2])) * 2.5
    max_rad = max(4, int(round(0.016 * peri)))
    content = None
    if luma is not None and chroma is not None:
        content = _is_stamp_content(luma, chroma, bg_l, hard)
    for fx, fy, depth in pts:
        if depth < min_depth:
            continue
        if 0 <= fy < core.shape[0] and 0 <= fx < core.shape[1] and core[fy, fx] > 0:
            continue
        # 谷底点本身若是图稿，跳过（避免在猫毛上挖洞）
        if content is not None and content[fy, fx]:
            continue
        rad = int(np.clip(round(depth * 0.5), 2, max_rad))
        blob = np.zeros_like(out)
        cv2.circle(blob, (fx, fy), rad, 255, -1)
        blob[core > 0] = 0
        if content is not None:
            blob[content] = 0
        # 圆内只清非图稿；进一步限制为近黑，避免误伤中灰票纸
        if luma is not None and chroma is not None:
            blob[~_is_photo_black_bg(luma, chroma, bg_l, hard, loose=True)] = 0
        out[blob > 0] = 0
    out = _lock_core_opaque(out, core)
    n, labels, stats, _ = cv2.connectedComponentsWithStats((out > 0).astype(np.uint8), connectivity=8)
    if n > 1:
        largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
        kept = (labels == largest).astype(np.uint8) * 255
        out = _lock_core_opaque(kept, core)
    return out


def _scrub_black_band_outside_core(
    alpha: np.ndarray,
    core: np.ndarray,
    luma: np.ndarray,
    chroma: np.ndarray,
    bg_l: float,
    hard: float,
) -> np.ndarray:
    """
    保护区外只清「拍摄黑底」；票纸/彩墨/暗色猫毛一律保留。
    """
    out = alpha.copy()
    band = (out > 0) & (core == 0)
    content = _is_stamp_content(luma, chroma, bg_l, hard)
    true_bg = band & _is_photo_black_bg(luma, chroma, bg_l, hard) & (~content)
    out[true_bg] = 0
    return _lock_core_opaque(out, core)


def _peel_outer_black_fringe(
    alpha: np.ndarray,
    core: np.ndarray,
    luma: np.ndarray,
    chroma: np.ndarray,
    bg_l: float,
    hard: float,
    max_depth: float = 6.0,
    passes: int = 6,
) -> np.ndarray:
    """
    从轮廓外向内剥离齿孔外黑边与抗锯齿灰边。
    严禁误伤票面图稿（含齿孔内侧暗色猫毛）：只抠真黑底/中灰晕边。
    """
    out = alpha.copy()
    content = _is_stamp_content(luma, chroma, bg_l, hard)
    aa = _is_aa_gray_fringe(luma, chroma, hard)
    k3 = np.ones((3, 3), np.uint8)
    k5 = np.ones((5, 5), np.uint8)
    for _ in range(max(1, passes)):
        binary = (out > 0).astype(np.uint8) * 255
        dist_in = cv2.distanceTransform(binary, cv2.DIST_L2, 3)
        touch = cv2.dilate((out == 0).astype(np.uint8) * 255, k5) > 0
        ring = (out > 0) & (core == 0) & (~content) & ((dist_in <= max_depth) | touch)
        kill = ring & (
            _is_photo_black_bg(luma, chroma, bg_l, hard, loose=True) | aa
        )
        if not np.any(kill):
            break
        out[kill] = 0

    # 最外圈：只抠非图稿的黑底/灰晕，不动猫毛等 content
    binary = (out > 0).astype(np.uint8) * 255
    dist_in = cv2.distanceTransform(binary, cv2.DIST_L2, 3)
    outer = (out > 0) & (core == 0) & (dist_in <= 2.0) & (~content)
    out[outer & (_is_photo_black_bg(luma, chroma, bg_l, hard, loose=True) | aa)] = 0
    touch = cv2.dilate((out == 0).astype(np.uint8) * 255, k3) > 0
    extra = (out > 0) & (core == 0) & touch & (~content)
    out[extra & (aa | _is_photo_black_bg(luma, chroma, bg_l, hard, loose=True))] = 0
    return _lock_core_opaque(out, core)


def _carve_convexity_valleys(mask: np.ndarray, min_depth: float | None = None) -> np.ndarray:
    """兼容旧调用：无 core 时整图轻挖。"""
    core = np.zeros_like(mask)
    return _carve_tooth_valleys_outside_core(mask, core, min_depth=min_depth)


def _luma_chroma(rgb: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    r = rgb[:, :, 0].astype(np.float32)
    g = rgb[:, :, 1].astype(np.float32)
    b = rgb[:, :, 2].astype(np.float32)
    luma = 0.299 * r + 0.587 * g + 0.114 * b
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
    skin = _is_skin_rgb(r, g, b)
    return luma, chroma, skin


def _is_dark_scene(mode: str, luma: np.ndarray) -> bool:
    border_luma = float(
        np.median(np.concatenate([luma[0, :], luma[-1, :], luma[:, 0], luma[:, -1]]))
    )
    border_dark_frac = float(
        np.mean(
            np.concatenate(
                [
                    luma[0, :] < 55,
                    luma[-1, :] < 55,
                    luma[:, 0] < 55,
                    luma[:, -1] < 55,
                ]
            )
        )
    )
    return ("dark" in mode) or border_luma < 70 or border_dark_frac > 0.45


def _estimate_black_bg_luma(luma: np.ndarray) -> float:
    border = np.concatenate([luma[0, :], luma[-1, :], luma[:, 0], luma[:, -1]])
    bg = float(np.percentile(border, 35))
    # 拍摄约定黑底；防止过曝把阈值抬太高
    return float(min(max(bg, 0.0), 42.0))


def _keep_largest_cc(mask: np.ndarray) -> np.ndarray:
    bin_m = (mask > 0).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(bin_m, connectivity=8)
    if n <= 1:
        return bin_m * 255
    largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    return (labels == largest).astype(np.uint8) * 255


def _drop_border_specks(mask: np.ndarray, max_area_ratio: float = 0.12) -> np.ndarray:
    """
    只丢掉「已分离且贴边」的小连通域（邻票残片）。
    不做强开运算：否则会切断票面细部（毛发/文字）再被 largest-cc 丢掉。
    """
    bin_m = (mask > 0).astype(np.uint8)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(bin_m, connectivity=8)
    if n <= 1:
        return bin_m * 255
    h, w = mask.shape[:2]
    largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    main_area = float(stats[largest, cv2.CC_STAT_AREA])
    out = (labels == largest).astype(np.uint8)
    for i in range(1, n):
        if i == largest:
            continue
        area = float(stats[i, cv2.CC_STAT_AREA])
        # 只丢很小的碎块；稍大的可能是主票被误切的部分，一并并回
        if area >= max_area_ratio * main_area:
            out[labels == i] = 1
            continue
        x, y, bw, bh = (
            int(stats[i, cv2.CC_STAT_LEFT]),
            int(stats[i, cv2.CC_STAT_TOP]),
            int(stats[i, cv2.CC_STAT_WIDTH]),
            int(stats[i, cv2.CC_STAT_HEIGHT]),
        )
        touches = x <= 2 or y <= 2 or x + bw >= w - 2 or y + bh >= h - 2
        if touches and area < max_area_ratio * main_area:
            continue  # drop neighbor scrap
        if area < 0.02 * main_area:
            continue
        out[labels == i] = 1
    return out.astype(np.uint8) * 255


def _build_edge_mask(rgb: np.ndarray, mode: str) -> np.ndarray:
    """
    真实边缘 Mask（含齿孔凹凸）。
    严禁强闭运算：CLOSE 会把齿孔谷填平，导致凹陷处变成不透明白边。
    """
    luma, chroma, skin = _luma_chroma(rgb)
    dark_scene = _is_dark_scene(mode, luma)

    if dark_scene:
        bg_l = _estimate_black_bg_luma(luma)
        hard = max(bg_l + 22.0, 48.0)
        # 亮票纸种子
        raw = ((luma > hard) & (luma < 252) & (~skin)).astype(np.uint8) * 255
        raw = cv2.morphologyEx(raw, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8), iterations=1)
        raw = _keep_largest_cc(raw)
        # 向暗色图稿扩展（猫毛/文字），但不吃进拍摄黑底
        k = np.ones((3, 3), np.uint8)
        grow = raw.copy()
        allow = (
            ((luma > hard) | ((luma > bg_l + 12.0) & (chroma >= 10.0)))
            & (luma < 252)
            & (~skin)
            & (~_is_photo_black_bg(luma, chroma, bg_l, hard))
        ).astype(np.uint8) * 255
        for _ in range(16):
            dil = cv2.dilate(grow, k)
            nxt = np.where((dil > 0) & (allow > 0), 255, 0).astype(np.uint8)
            if np.array_equal(nxt, grow):
                break
            grow = nxt
        grow = _keep_largest_cc(grow)
        grow = _drop_border_specks(grow)
        tooth = max(4, int(round(0.028 * min(luma.shape))))
        return _fill_mask_holes(grow, border_guard=max(2, tooth // 2))

    # 浅底：用图稿+纸边种子，仍避免强 CLOSE
    art = (chroma > 26) & (~skin)
    paper = (luma > 155) & (chroma < 55) & (~skin)
    grow = (art | paper).astype(np.uint8) * 255
    grow = cv2.morphologyEx(grow, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8), iterations=1)
    grow = _keep_largest_cc(grow)
    grow = _drop_border_specks(grow)
    tooth = max(3, int(round(0.022 * min(luma.shape))))
    edge = _fill_mask_holes(grow, border_guard=max(2, tooth // 2))
    if float(np.mean(edge > 0)) < 0.08:
        return np.full(luma.shape, 255, dtype=np.uint8)
    return edge


def _despill_black_fringe(
    rgb: np.ndarray, alpha: np.ndarray, core: np.ndarray | None = None
) -> tuple[np.ndarray, np.ndarray]:
    """
    半透明齿缘去黑边，并清掉低透明度「雾边」。
    保护区（core）内严禁任何抠改。
    """
    a = alpha.astype(np.float32) / 255.0
    out = rgb.astype(np.float32)
    luma = 0.299 * out[:, :, 0] + 0.587 * out[:, :, 1] + 0.114 * out[:, :, 2]
    mx = np.maximum(np.maximum(out[:, :, 0], out[:, :, 1]), out[:, :, 2])
    mn = np.minimum(np.minimum(out[:, :, 0], out[:, :, 1]), out[:, :, 2])
    chroma = mx - mn
    alpha = alpha.copy()
    protected = (core > 0) if core is not None and np.any(core) else np.zeros(alpha.shape, dtype=bool)

    # 有色彩的图稿 / 够亮票纸：despill 不得动（避免咬齿孔内侧猫毛）
    art = (chroma >= 12.0) | (luma >= 125.0)
    safe = protected | art

    # 弱半透明直接掐掉（保护区与图稿除外）
    kill = (a < 0.28) & (~safe)
    binary = (alpha > 0).astype(np.uint8) * 255
    dist_in = cv2.distanceTransform(binary, cv2.DIST_L2, 3)
    # 外圈近黑残边（低彩）
    rim_black = (
        (a >= 0.28)
        & (~safe)
        & (dist_in <= 3.5)
        & (luma < 68.0)
        & (chroma < 18.0)
    )
    # 中灰抗锯齿边：低彩且不够亮
    aa_tip = (~safe) & (dist_in <= 2.2) & (luma < 125.0) & (chroma < 14.0)
    alpha[kill | rim_black | aa_tip] = 0
    alpha = _lock_core_opaque(alpha, core)
    a = alpha.astype(np.float32) / 255.0
    # 半透明灰边掐掉；有色彩图稿不碰
    weak = (a > 0.0) & (a < 0.85) & (~safe) & (chroma < 14.0)
    alpha[weak] = 0
    alpha = _lock_core_opaque(alpha, core)
    a = alpha.astype(np.float32) / 255.0
    out[a < 0.02] = 0
    return out.astype(np.uint8), _lock_core_opaque(alpha, core)


def _mask_to_alpha(
    rgb: np.ndarray, edge_mask: np.ndarray, mode: str
) -> tuple[np.ndarray, np.ndarray]:
    """
    变换后：用矫正 RGB 重抠边缘，再在齿孔带挖凹陷。
    返回 (alpha, core)；core 内严禁抠透明。
    """
    luma, chroma, skin = _luma_chroma(rgb)
    dark_scene = _is_dark_scene(mode, luma)
    h, w = luma.shape[:2]
    guide = cv2.dilate((edge_mask > 0).astype(np.uint8) * 255, np.ones((9, 9), np.uint8), iterations=1)
    tooth = max(4, int(round(0.034 * min(h, w))))

    if dark_scene:
        bg_l = _estimate_black_bg_luma(luma)
        hard = max(bg_l + 22.0, 48.0)

        paper = ((luma > hard) & (luma < 252) & (~skin)).astype(np.uint8) * 255
        paper = cv2.bitwise_and(paper, guide)
        paper = cv2.morphologyEx(paper, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8), iterations=1)
        paper = _keep_largest_cc(paper)
        # 从亮票纸扩展进暗色图稿；禁止低彩近黑（拍摄底）长进轮廓
        allow = (
            ((luma > hard) | ((luma > bg_l + 12.0) & (chroma >= 10.0)))
            & (luma < 252)
            & (~skin)
            & (~_is_photo_black_bg(luma, chroma, bg_l, hard))
        ).astype(np.uint8) * 255
        allow = cv2.bitwise_and(allow, guide)
        k3 = np.ones((3, 3), np.uint8)
        grow = paper.copy()
        for _ in range(20):
            dil = cv2.dilate(grow, k3)
            nxt = np.where((dil > 0) & (allow > 0), 255, 0).astype(np.uint8)
            if np.array_equal(nxt, grow):
                break
            grow = nxt
        grow = _keep_largest_cc(grow)
        grow = _drop_border_specks(grow)
        edge = _fill_mask_holes(grow, border_guard=3)
        edge = _keep_largest_cc(edge)

        # 关键：按齿孔平均深度定内容保护区，区内永不抠
        core, inset = _tooth_safe_core(edge)

        alpha = np.zeros((h, w), dtype=np.uint8)
        alpha[edge > 0] = 255
        alpha = _lock_core_opaque(alpha, core)
        # 保护区外：清拍摄黑底（保留猫毛/票纸）
        alpha = _scrub_black_band_outside_core(alpha, core, luma, chroma, bg_l, hard)
        alpha = _lock_core_opaque(alpha, core)
        # 凸包齿谷：只挖黑底，不挖图稿
        alpha = _carve_tooth_valleys_outside_core(
            alpha,
            core,
            min_depth=max(2.0, inset * 0.28),
            luma=luma,
            chroma=chroma,
            bg_l=bg_l,
            hard=hard,
        )
        alpha = _lock_core_opaque(alpha, core)

        # 挖谷后禁止 fill_holes：否则会把齿谷黑底重新填实
        alpha = _keep_largest_cc(alpha)
        alpha = _drop_border_specks(alpha)
        alpha = _drop_dark_outside_specks(alpha, luma, chroma, bg_l, hard)
        alpha = _lock_core_opaque(alpha, core)
        alpha = _scrub_black_band_outside_core(alpha, core, luma, chroma, bg_l, hard)
        # 齿孔外黑边 + 抗锯齿灰边（多趟清抬亮黑晕）
        alpha = _peel_outer_black_fringe(alpha, core, luma, chroma, bg_l, hard, max_depth=9.0, passes=10)
        alpha = _lock_core_opaque(alpha, core)
        alpha = _drop_dark_outside_specks(alpha, luma, chroma, bg_l, hard)
        alpha = _lock_core_opaque(alpha, core)

        binary = (alpha > 0).astype(np.uint8) * 255
        dist_in = cv2.distanceTransform(binary, cv2.DIST_L2, 3)
        # 外圈只保留够亮票纸或明显彩墨，避免中灰黑边残留
        rim_keep = _is_rim_keep_content(luma, chroma, bg_l, hard)
        aa = _is_aa_gray_fringe(luma, chroma, hard)
        dark_rim = (
            (alpha > 0)
            & (core == 0)
            & (dist_in < 3.2)
            & (~rim_keep)
            & (
                _is_photo_black_bg(luma, chroma, bg_l, hard, loose=True)
                | aa
                | ((luma < max(hard + 36.0, 120.0)) & (chroma < 16.0))
            )
        )
        alpha[dark_rim] = 0
        return _lock_core_opaque(alpha, core), core

    edge = _fill_mask_holes((edge_mask > 0).astype(np.uint8) * 255, border_guard=max(tooth // 2, 3))
    edge = _keep_largest_cc(edge)
    edge = _drop_border_specks(edge)
    band_px = max(2, int(round(0.02 * min(h, w))))
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (band_px * 2 + 1, band_px * 2 + 1))
    core = cv2.erode(edge, k, iterations=1)
    band = (edge > 0) & (core == 0)
    outside = edge == 0
    border = np.concatenate([luma[0, :], luma[-1, :], luma[:, 0], luma[:, -1]])
    if float(np.mean(outside)) > 0.01:
        bg = float(np.median(luma[outside]))
    else:
        bg = float(np.median(border))
    alpha = edge.copy()
    # 灰桌面/浅底：放宽近背景判定，清掉齿孔外灰边
    near_bg = (np.abs(luma - bg) < 28.0) & (chroma < 36)
    grayish = (luma >= 70.0) & (luma <= 200.0) & (chroma < 22.0)
    alpha[band & (near_bg | grayish)] = 0
    alpha[outside & (near_bg | grayish)] = 0
    alpha = _lock_core_opaque(alpha, core)
    alpha = _carve_convexity_valleys(alpha, min_depth=max(3.0, tooth * 0.65))
    alpha = _lock_core_opaque(alpha, core)
    alpha = _keep_largest_cc(alpha)
    alpha = _drop_border_specks(alpha)
    alpha = _lock_core_opaque(alpha, core)

    binary = (alpha > 0).astype(np.uint8) * 255
    dist_in = cv2.distanceTransform(binary, cv2.DIST_L2, 3)
    # 外圈灰边直接抠掉，不再留半透明雾边
    outer_gray = (
        (alpha > 0)
        & (core == 0)
        & (dist_in <= 2.5)
        & (chroma < 24.0)
        & (np.abs(luma - bg) < 36.0)
    )
    alpha[outer_gray] = 0
    soft = (alpha > 0) & (core == 0) & (dist_in < 1.25) & (cv2.erode(binary, np.ones((3, 3), np.uint8)) == 0)
    alpha[soft] = 0
    return _lock_core_opaque(alpha, core), core


def _trim_by_alpha(rgb: np.ndarray, alpha: np.ndarray, pad_ratio: float = 0.0) -> tuple[np.ndarray, np.ndarray]:
    """贴紧不透明包围盒；默认不加 pad，避免透明边框被当成「底板」。"""
    ys, xs = np.where(alpha > 0)
    if len(xs) < 20:
        return rgb, alpha
    h, w = alpha.shape[:2]
    pad = max(0, int(round(pad_ratio * max(h, w))))
    x0 = max(0, int(xs.min()) - pad)
    y0 = max(0, int(ys.min()) - pad)
    x1 = min(w, int(xs.max()) + 1 + pad)
    y1 = min(h, int(ys.max()) + 1 + pad)
    return rgb[y0:y1, x0:x1], alpha[y0:y1, x0:x1]


def _contour_points(alpha: np.ndarray, max_points: int = 180) -> list[list[int]]:
    cnt = _largest_contour((alpha > 0).astype(np.uint8) * 255)
    if cnt is None:
        return []
    peri = cv2.arcLength(cnt, True)
    approx = cv2.approxPolyDP(cnt, max(1.0, 0.0025 * peri), True)
    pts = approx.reshape(-1, 2)
    if len(pts) > max_points:
        idx = np.linspace(0, len(pts) - 1, max_points).astype(int)
        pts = pts[idx]
    return [[int(x), int(y)] for x, y in pts]


def _quality_for_crop(rgb: np.ndarray, alpha: np.ndarray, mode: str) -> dict[str, Any]:
    cover = float(np.mean(alpha > 0))
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    lap = cv2.Laplacian(gray, cv2.CV_64F).var()
    blur_score = float(np.clip(lap / 400.0, 0.0, 1.0))
    edge_score = float(np.clip(1.0 - abs(cover - 0.82) * 2.5, 0.0, 1.0))
    # 紧贴裁切后 cover 接近 1.0 是正常的，不因此强制复核
    need_review = (
        cover < 0.50
        or blur_score < 0.18
        or mode.endswith("-aabb")
        or mode == "fallback-box"
    )
    return {
        "edge_score": round(edge_score, 3),
        "blur_score": round(blur_score, 3),
        "cover": round(cover, 3),
        "need_review": need_review,
    }


def _is_skin_rgb(r: np.ndarray, g: np.ndarray, b: np.ndarray) -> np.ndarray:
    maxc = np.maximum(np.maximum(r, g), b)
    minc = np.minimum(np.minimum(r, g), b)
    chroma = maxc - minc
    y = 0.299 * r + 0.587 * g + 0.114 * b
    return (
        (r > 95)
        & (g > 40)
        & (b > 20)
        & (r > g)
        & (r > b)
        & (chroma > 38)
        & (np.abs(r - g) > 15)
        & (y < 195)
    )


def _mask_dark_island(
    luma: np.ndarray, skin: np.ndarray, chroma: np.ndarray | None = None, thr: float = 55
) -> np.ndarray:
    """黑底/黑卡：亮色票面岛（含白边）。thr 越高越不含灰/红底。"""
    mask = ((luma > thr) & (luma < 252) & (~skin)).astype(np.uint8) * 255
    # 黑卡外红棕底：中等亮度偏红，排除
    if chroma is not None:
        warm_bg = (luma >= thr) & (luma < 170) & (chroma > 18) & (chroma < 70)
        # 仅当红色通道主导时剔除（相册红框/皮底）
        # 这里没有 r 通道，交给调用方；先按低饱和中灰保留
    mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, np.ones((7, 7), np.uint8), iterations=2)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    return mask


def _mask_art_paper(luma: np.ndarray, chroma: np.ndarray, skin: np.ndarray) -> np.ndarray:
    """灰底护邮袋：彩色图稿扩进白边。"""
    art = (chroma > 26) & (~skin)
    paper = (luma > 155) & (chroma < 55) & (~skin)
    cardboard = (luma >= 100) & (luma <= 155) & (chroma < 28) & (~skin)
    grow = art.astype(np.uint8) * 255
    grow = cv2.morphologyEx(grow, cv2.MORPH_CLOSE, np.ones((9, 9), np.uint8))
    k = np.ones((3, 3), np.uint8)
    paper_u8 = paper.astype(np.uint8) * 255
    card_u8 = cardboard.astype(np.uint8) * 255
    for _ in range(6):
        dil = cv2.dilate(grow, k)
        grow = np.where(
            (dil > 0) & (card_u8 == 0) & ((grow > 0) | (paper_u8 > 0)),
            255,
            0,
        ).astype(np.uint8)
    grow = cv2.morphologyEx(grow, cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8))
    if float(np.mean(grow > 0)) < 0.06:
        grow = np.where((art | paper) & (~skin), 255, 0).astype(np.uint8)
        grow = cv2.morphologyEx(grow, cv2.MORPH_CLOSE, np.ones((7, 7), np.uint8))
    return grow


def _mask_score(mask: np.ndarray) -> tuple[float, np.ndarray | None]:
    """票面矩形度打分：越大越好。"""
    cnt = _largest_contour(mask)
    if cnt is None:
        return -1.0, None
    area = float(cv2.contourArea(cnt))
    if area < 80:
        return -1.0, None
    rect = cv2.minAreaRect(cnt)
    bw, bh = rect[1]
    if min(bw, bh) < 8:
        return -1.0, None
    sol = area / max(1.0, float(bw * bh))
    aspect = max(bw, bh) / max(1e-6, min(bw, bh))
    if aspect > 3.8 or aspect < 0.45:
        return -1.0, None
    # 过碎的不规则斑块（如只扣出猫身）solidity 低
    if sol < 0.55:
        return -1.0, None
    h, w = mask.shape[:2]
    cover = area / max(1.0, float(h * w))
    score = sol * sol * np.sqrt(area) * (1.0 if 0.55 <= aspect <= 3.2 else 0.75)
    # 太小的碎斑 / 几乎铺满整幅（吃进外框）都扣分
    if cover < 0.12:
        score *= 0.4
    if cover > 0.88:
        score *= 0.15
    return float(score), cnt


def _heuristic_stamp_mask(rgb: np.ndarray) -> tuple[np.ndarray, str]:
    r = rgb[:, :, 0].astype(np.float32)
    g = rgb[:, :, 1].astype(np.float32)
    b = rgb[:, :, 2].astype(np.float32)
    luma = 0.299 * r + 0.587 * g + 0.114 * b
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
    skin = _is_skin_rgb(r, g, b)
    dark_frac = float(np.mean(luma < 55))
    row_dark = np.mean(luma < 48, axis=1)
    has_black_mount = float(np.mean(row_dark > 0.5)) > 0.06

    if has_black_mount and dark_frac < 0.45:
        stampish = ((luma > 100) & (~skin)).astype(np.uint8) * 255
        stampish = cv2.morphologyEx(stampish, cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8), iterations=2)
        ff = stampish.copy()
        ah, aw = ff.shape[:2]
        flood = np.zeros((ah + 2, aw + 2), np.uint8)
        for x in range(aw):
            if ff[0, x]:
                cv2.floodFill(ff, flood, (x, 0), 0)
            if ff[ah - 1, x]:
                cv2.floodFill(ff, flood, (x, ah - 1), 0)
        for y in range(ah):
            if ff[y, 0]:
                cv2.floodFill(ff, flood, (0, y), 0)
            if ff[y, aw - 1]:
                cv2.floodFill(ff, flood, (aw - 1, y), 0)
        dark = cv2.morphologyEx(ff, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
        if float(np.mean(dark > 0)) < 0.08:
            dark = _mask_dark_island(luma, skin, chroma, thr=100)
    else:
        dark = _mask_dark_island(luma, skin, chroma, thr=50 if dark_frac > 0.2 else 70)
    light = _mask_art_paper(luma, chroma, skin)
    s_dark, _ = _mask_score(dark)
    s_light, _ = _mask_score(light)

    if dark_frac > 0.18 or has_black_mount:
        if s_dark >= 0 and s_dark >= s_light * 0.75:
            return dark, "dark"
        if s_light >= 0:
            return light, "light"
        return dark, "dark"

    if s_light >= 0 and s_light >= s_dark:
        return light, "light"
    if s_dark >= 0:
        return dark, "dark"
    return light if float(np.mean(light > 0)) >= float(np.mean(dark > 0)) else dark, "light"


def _grabcut_mask(rgb: np.ndarray, seed: np.ndarray | None = None) -> np.ndarray | None:
    """GrabCut 像素级抠图（本机替代 SAM）。"""
    h, w = rgb.shape[:2]
    if min(h, w) < 40:
        return None
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    gc = np.full((h, w), cv2.GC_PR_BGD, dtype=np.uint8)
    border = max(2, int(0.02 * min(h, w)))
    gc[:border, :] = cv2.GC_BGD
    gc[-border:, :] = cv2.GC_BGD
    gc[:, :border] = cv2.GC_BGD
    gc[:, -border:] = cv2.GC_BGD

    if seed is not None and float(np.mean(seed > 0)) > 0.05:
        # 启发式种子：前景/背景
        gc[seed > 0] = cv2.GC_PR_FGD
        # 种子核心更确信
        core = cv2.erode(seed, np.ones((5, 5), np.uint8), iterations=1)
        gc[core > 0] = cv2.GC_FGD
        mode = cv2.GC_INIT_WITH_MASK
        rect = None
    else:
        # 无种子：用内缩矩形
        m = max(4, int(0.06 * min(h, w)))
        rect = (m, m, max(1, w - 2 * m), max(1, h - 2 * m))
        mode = cv2.GC_INIT_WITH_RECT

    bgd = np.zeros((1, 65), np.float64)
    fgd = np.zeros((1, 65), np.float64)
    try:
        cv2.grabCut(bgr, gc, rect, bgd, fgd, 4, mode)
    except Exception:
        return None
    mask = np.where((gc == cv2.GC_FGD) | (gc == cv2.GC_PR_FGD), 255, 0).astype(np.uint8)
    mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8), iterations=2)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    if float(np.mean(mask > 0)) < 0.05:
        return None
    return mask


def _stamp_mask(rgb: np.ndarray) -> tuple[np.ndarray, str]:
    """启发式 + GrabCut 竞选，优先更像矩形票面的掩膜。"""
    heur, mode = _heuristic_stamp_mask(rgb)
    s_h, _ = _mask_score(heur)
    gc = _grabcut_mask(rgb, seed=heur)
    if gc is not None:
        s_g, _ = _mask_score(gc)
        a_h = float(np.mean(heur > 0))
        a_g = float(np.mean(gc > 0))
        # GrabCut 面积明显偏小 → 图稿剪影，拒绝（瓷器/猫身常见）
        if a_h > 0.05 and a_g < a_h * 0.82:
            return heur, mode
        # 矩形度不够也不采用
        cnt_g = _largest_contour(gc)
        if cnt_g is not None:
            area = float(cv2.contourArea(cnt_g))
            bw, bh = cv2.minAreaRect(cnt_g)[1]
            sol = area / max(1.0, float(bw * bh))
            if sol < 0.70:
                return heur, mode
        if s_g >= 0 and s_g * 1.05 >= s_h:
            return gc, mode + "+grab"
    return heur, mode


def _largest_contour(mask: np.ndarray) -> np.ndarray | None:
    cnts, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    if not cnts:
        return None
    h, w = mask.shape[:2]
    area_img = float(h * w)
    best = None
    best_score = -1.0
    cx0, cy0 = w * 0.5, h * 0.5
    for c in cnts:
        area = float(cv2.contourArea(c))
        cover = area / max(1.0, area_img)
        if cover < 0.05 or cover > 0.97:
            continue
        x, y, bw, bh = cv2.boundingRect(c)
        aspect = max(bw, bh) / max(1, min(bw, bh))
        if aspect > 3.8:
            continue
        m = cv2.moments(c)
        if m["m00"] < 1:
            continue
        mx, my = m["m10"] / m["m00"], m["m01"] / m["m00"]
        dist = float(np.hypot(mx - cx0, my - cy0) / max(1.0, np.hypot(w, h)))
        score = area * (1.25 - dist)
        if score > best_score:
            best_score = score
            best = c
    return best if best is not None else max(cnts, key=cv2.contourArea)


def _order_box_points(pts: np.ndarray) -> np.ndarray:
    """四点排序为 TL, TR, BR, BL。"""
    pts = pts.astype(np.float32)
    s = pts.sum(axis=1)
    diff = np.diff(pts, axis=1).reshape(-1)
    tl = pts[np.argmin(s)]
    br = pts[np.argmax(s)]
    tr = pts[np.argmin(diff)]
    bl = pts[np.argmax(diff)]
    return np.array([tl, tr, br, bl], dtype=np.float32)


def _top_edge_angle(ordered: np.ndarray) -> float:
    tl, tr = ordered[0], ordered[1]
    return float(np.rad2deg(np.arctan2(tr[1] - tl[1], tr[0] - tl[0])))


def _expand_ordered_box(ordered: np.ndarray, ratio: float = 0.02) -> np.ndarray:
    cx = float(np.mean(ordered[:, 0]))
    cy = float(np.mean(ordered[:, 1]))
    out = []
    for p in ordered:
        out.append([cx + (p[0] - cx) * (1.0 + ratio), cy + (p[1] - cy) * (1.0 + ratio)])
    return np.array(out, dtype=np.float32)


def _perspective_size(ordered: np.ndarray) -> tuple[int, int]:
    w = int(round(max(np.linalg.norm(ordered[1] - ordered[0]), np.linalg.norm(ordered[2] - ordered[3]))))
    h = int(round(max(np.linalg.norm(ordered[3] - ordered[0]), np.linalg.norm(ordered[2] - ordered[1]))))
    return max(32, w), max(32, h)


def _warp_by_box(
    rgb: np.ndarray, ordered: np.ndarray, expand: float = 0.02, fill=(236, 232, 224)
) -> tuple[np.ndarray, float]:
    ordered = _expand_ordered_box(ordered, expand)
    w, h = _perspective_size(ordered)
    dst = np.array([[0, 0], [w - 1, 0], [w - 1, h - 1], [0, h - 1]], dtype=np.float32)
    M = cv2.getPerspectiveTransform(ordered, dst)
    warped = cv2.warpPerspective(
        rgb,
        M,
        (w, h),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=fill,
    )
    return warped, _top_edge_angle(ordered)


def _warp_rgb_and_mask(
    rgb: np.ndarray,
    edge_mask: np.ndarray,
    ordered: np.ndarray,
    expand: float = 0.035,
    fill=(0, 0, 0),
) -> tuple[np.ndarray, np.ndarray, np.ndarray, list[list[float]]]:
    """同一透视矩阵同时变换 RGB 与真实边缘 Mask。默认黑边，避免奶油色填充冒充票纸。"""
    src = _expand_ordered_box(ordered, expand)
    w, h = _perspective_size(src)
    dst = np.array([[0, 0], [w - 1, 0], [w - 1, h - 1], [0, h - 1]], dtype=np.float32)
    M = cv2.getPerspectiveTransform(src, dst)
    warped = cv2.warpPerspective(
        rgb, M, (w, h), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=fill
    )
    warped_mask = cv2.warpPerspective(
        edge_mask, M, (w, h), flags=cv2.INTER_NEAREST, borderMode=cv2.BORDER_CONSTANT, borderValue=0
    )
    corners = [[float(p[0]), float(p[1])] for p in src]
    return warped, warped_mask, M, corners


def _hough_fine_angle(rgb: np.ndarray) -> float:
    """用接近水平的长边精修倾角（度）。"""
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    blur = cv2.GaussianBlur(gray, (3, 3), 0)
    edges = cv2.Canny(blur, 40, 120)
    h, w = gray.shape[:2]
    min_len = max(20, int(0.4 * min(w, h)))
    lines = cv2.HoughLinesP(edges, 1, np.pi / 180, 35, minLineLength=min_len, maxLineGap=6)
    if lines is None:
        return 0.0
    votes: list[tuple[float, float]] = []
    for x1, y1, x2, y2 in lines.reshape(-1, 4):
        ang = float(np.rad2deg(np.arctan2(y2 - y1, x2 - x1)))
        while ang > 45:
            ang -= 90
        while ang < -45:
            ang += 90
        if abs(ang) > 12:
            continue
        length = float(np.hypot(x2 - x1, y2 - y1))
        votes.append((ang, length))
    if not votes:
        return 0.0
    votes.sort(key=lambda t: t[0])
    total = sum(v[1] for v in votes)
    acc = 0.0
    for ang, length in votes:
        acc += length
        if acc >= total * 0.5:
            return float(ang)
    return float(votes[len(votes) // 2][0])


def _rotate_small(rgb: np.ndarray, angle_deg: float, fill=(0, 0, 0)) -> np.ndarray:
    """默认黑边填充：黑底抠图时奶油色填充会变成假「票纸底色」。"""
    if abs(angle_deg) < 0.25:
        return rgb
    h, w = rgb.shape[:2]
    M = cv2.getRotationMatrix2D((w / 2.0, h / 2.0), -angle_deg, 1.0)
    cos, sin = abs(M[0, 0]), abs(M[0, 1])
    nw, nh = int(h * sin + w * cos), int(h * cos + w * sin)
    M[0, 2] += nw / 2.0 - w / 2.0
    M[1, 2] += nh / 2.0 - h / 2.0
    return cv2.warpAffine(
        rgb, M, (nw, nh), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=fill
    )


def _rotate_small_mask(mask: np.ndarray, angle_deg: float) -> np.ndarray:
    if abs(angle_deg) < 0.25:
        return mask
    h, w = mask.shape[:2]
    M = cv2.getRotationMatrix2D((w / 2.0, h / 2.0), -angle_deg, 1.0)
    cos, sin = abs(M[0, 0]), abs(M[0, 1])
    nw, nh = int(h * sin + w * cos), int(h * cos + w * sin)
    M[0, 2] += nw / 2.0 - w / 2.0
    M[1, 2] += nh / 2.0 - h / 2.0
    out = cv2.warpAffine(
        mask, M, (nw, nh), flags=cv2.INTER_NEAREST, borderMode=cv2.BORDER_CONSTANT, borderValue=0
    )
    return (out > 127).astype(np.uint8) * 255


def refine_crop_rgb(rgb: np.ndarray, angle_hint: float = 0.0) -> tuple[np.ndarray, float, str]:
    """兼容旧调用：仅返回矫正 RGB。"""
    crop, _alpha, ang, mode, _corners = refine_stamp_pair(rgb, angle_hint=angle_hint)
    return crop, ang, mode


def _patch_text_features(gray: np.ndarray, chroma: np.ndarray, luma: np.ndarray) -> dict[str, float]:
    """角落文字特征：纸面比例、横/竖笔画、墨迹对比。"""
    if gray.size < 16:
        return {"paper": 0.0, "horiz": 0.0, "vert": 0.0, "ink": 0.0, "latin": 0.0, "digit": 0.0}
    g = gray.astype(np.float32)
    paper = (luma > 165.0) & (chroma < 55.0)
    paper_f = float(np.mean(paper))
    gx = cv2.Sobel(g, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(g, cv2.CV_32F, 0, 1, ksize=3)
    # 只在浅底上的深墨统计，避开彩色图稿
    ink = paper & (luma < 145.0)
    if float(np.mean(ink)) < 0.004:
        ink = (luma < 130.0) & (chroma < 70.0)
    ink_f = float(np.mean(ink))
    if np.any(ink):
        horiz = float(np.mean(np.abs(gy[ink])))
        vert = float(np.mean(np.abs(gx[ink])))
    else:
        horiz = float(np.mean(np.abs(gy)))
        vert = float(np.mean(np.abs(gx)))
    # 横排拉丁（CHINA）：横向笔画占优 + 有纸面
    latin = paper_f * ink_f * (horiz / (vert + 1e-3)) * min(horiz, 40.0)
    # 面值数字区：小块深墨、横竖都有
    digit = paper_f * ink_f * min(horiz, vert) * (1.0 + 0.4 * min(horiz, vert) / (max(horiz, vert) + 1e-3))
    return {
        "paper": paper_f,
        "horiz": horiz,
        "vert": vert,
        "ink": ink_f,
        "latin": float(latin),
        "digit": float(digit),
    }


def _upright_score(rgb: np.ndarray) -> float:
    """
    中国邮票阅读正向：
    - 右上常见横排 CHINA
    - 左下常见面值 1.20元
    - 人物/彩稿重心偏上（倒立时头在下方）
    - 左缘浅底竖排「中国邮政」
    横拍时「左边朝上 / 右边朝上」都靠四向竞选纠正。
    """
    h, w = rgb.shape[:2]
    if h < 24 or w < 24:
        return -1e9
    r = rgb[:, :, 0].astype(np.float32)
    g = rgb[:, :, 1].astype(np.float32)
    b = rgb[:, :, 2].astype(np.float32)
    luma = 0.299 * r + 0.587 * g + 0.114 * b
    chroma = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)

    hy = max(4, h // 5)
    hx = max(4, w // 3)
    tl = _patch_text_features(gray[:hy, :hx], chroma[:hy, :hx], luma[:hy, :hx])
    tr = _patch_text_features(gray[:hy, -hx:], chroma[:hy, -hx:], luma[:hy, -hx:])
    bl = _patch_text_features(gray[-hy:, :hx], chroma[-hy:, :hx], luma[-hy:, :hx])
    br = _patch_text_features(gray[-hy:, -hx:], chroma[-hy:, -hx:], luma[-hy:, -hx:])

    # 关键：右上横排 ∩ 左下面值同时成立（避免竖排字横躺后冒充 CHINA）
    combo = float(np.sqrt(max(tr["latin"], 1e-3) * max(bl["digit"], 1e-3)))
    score = (
        combo * 22.0
        + tr["latin"] * 1.8
        + bl["digit"] * 3.2
        + br["digit"] * 0.8
        + tl["vert"] * tl["paper"] * 0.015
        - bl["latin"] * 6.0
        - tr["digit"] * 3.0
        - tl["latin"] * 2.0
        - br["latin"] * 1.5
    )

    # 左缘竖排字（浅底竖笔），右缘不应更强
    bw = max(3, w // 12)
    left_f = _patch_text_features(gray[:, :bw], chroma[:, :bw], luma[:, :bw])
    right_f = _patch_text_features(gray[:, -bw:], chroma[:, -bw:], luma[:, -bw:])
    score += left_f["vert"] * left_f["paper"] * 0.03
    score -= right_f["horiz"] * right_f["paper"] * 0.025  # 侧躺时左缘字会变顶缘横笔

    # 彩稿/人物头：正向多在上半；倒立时高饱和跑到下半
    y_cut = int(h * 0.48)
    upper_c = float(np.mean(chroma[:y_cut, :]))
    lower_c = float(np.mean(chroma[y_cut:, :]))
    upper_ink = float(np.mean((luma[:y_cut, :] < 120) & (chroma[:y_cut, :] > 25)))
    lower_ink = float(np.mean((luma[y_cut:, :] < 120) & (chroma[y_cut:, :] > 25)))
    score += (upper_c - lower_c) * 0.7
    score += (upper_ink - lower_ink) * 40.0

    # 下缘应更「白」（面值条），上缘可有图稿顶到边
    top_paper = float(np.mean((luma[: max(2, h // 14), :] > 170) & (chroma[: max(2, h // 14), :] < 50)))
    bot_paper = float(np.mean((luma[-max(2, h // 14) :, :] > 170) & (chroma[-max(2, h // 14) :, :] < 50)))
    score += (bot_paper - top_paper) * 10.0

    aspect = h / max(1.0, float(w))
    # 侧躺竖票会变成扁图，且 combo 通常很弱 → 重罚
    if aspect < 0.82:
        score -= 55.0 + (0.82 - aspect) * 80.0
    elif 1.05 <= aspect <= 1.95:
        score += 12.0
    return float(score)


def _rotate_rgb_alpha(rgb: np.ndarray, alpha: np.ndarray, rot: int) -> tuple[np.ndarray, np.ndarray]:
    if rot % 360 == 0:
        return rgb, alpha
    code = {90: cv2.ROTATE_90_CLOCKWISE, 180: cv2.ROTATE_180, 270: cv2.ROTATE_90_COUNTERCLOCKWISE}.get(rot % 360)
    if code is None:
        return rgb, alpha
    return cv2.rotate(rgb, code), cv2.rotate(alpha, code)


def _upright_stamp(
    rgb: np.ndarray, alpha: np.ndarray
) -> tuple[np.ndarray, np.ndarray, int]:
    """在 0/90/180/270 中选阅读正向（兼容左朝上/右朝上横拍）。"""
    best_rot = 0
    best_score = -1e18
    best_rgb, best_a = rgb, alpha
    scores: dict[int, float] = {}
    for rot in (0, 90, 180, 270):
        rr, aa = _rotate_rgb_alpha(rgb, alpha, rot)
        if aa is not None and np.any(aa > 0):
            masked = rr.copy()
            masked[aa == 0] = 245
            sc = _upright_score(masked)
        else:
            sc = _upright_score(rr)
        scores[rot] = sc
        if sc > best_score:
            best_score = sc
            best_rot = rot
            best_rgb, best_a = rr, aa
    # 与次优过于接近时，偏向保持原朝向，避免误转 180
    ranked = sorted(scores.items(), key=lambda x: x[1], reverse=True)
    if len(ranked) >= 2 and ranked[0][0] != 0:
        lead, second = ranked[0][1], ranked[1][1]
        if lead - second < max(2.5, abs(lead) * 0.04) and 0 in scores and scores[0] >= second - 1.0:
            return rgb, alpha, 0
    return best_rgb, best_a, int(best_rot)


def refine_stamp_pair(
    rgb: np.ndarray, angle_hint: float = 0.0
) -> tuple[np.ndarray, np.ndarray, float, str, list[list[float]]]:
    """
    1) 主体 Mask 估四角
    2) 真实边缘 Mask（保留齿孔，无强闭运算）
    3) RGB + Mask 同一透视矩阵变换
    4) 变换后轻微细化 -> Alpha（齿孔凹陷透明）
    5) 内容朝向扶正（纠正横拍侧躺）
    """
    if rgb is None or rgb.size < 100:
        raise ValueError("empty roi")
    h0, w0 = rgb.shape[:2]
    inset = int(round(0.008 * min(w0, h0)))
    work = rgb[inset : h0 - inset, inset : w0 - inset].copy() if inset > 0 and min(w0, h0) > 48 else rgb.copy()

    body, mode = _stamp_mask(work)
    cnt = _largest_contour(body)
    def _finalize_flat(src_rgb: np.ndarray, src_mode: str, ang: float):
        edge = _build_edge_mask(src_rgb, src_mode)
        amode = "dark" if ("dark" in src_mode or _is_dark_scene(src_mode, _luma_chroma(src_rgb)[0])) else src_mode
        alpha, core = _mask_to_alpha(src_rgb, edge, amode)
        out, alpha = _despill_black_fringe(src_rgb, alpha, core)
        alpha = _lock_core_opaque(alpha, core)
        out, alpha = _trim_by_alpha(out, alpha)
        out, alpha, rot = _upright_stamp(out, alpha)
        if rot:
            ang = float(ang) + float(rot)
        return out, alpha, float(ang), amode if "dark" in amode else src_mode, []

    if cnt is None:
        return _finalize_flat(work, mode, float(angle_hint or 0.0))

    rect = cv2.minAreaRect(cnt)
    (bw, bh) = rect[1]
    if min(bw, bh) < 12:
        return _finalize_flat(work, mode, float(angle_hint or 0.0))

    ordered = _order_box_points(cv2.boxPoints(rect))
    ang = _top_edge_angle(ordered)
    if abs(ang) < 0.6:
        hough = _hough_fine_angle(work)
        if 0.4 <= abs(hough) <= 4.0:
            ang = hough

    # 接近 ±90° 的「倾角」多半是侧躺票，走 AABB 再靠 upright 扶正
    if abs(ang) > 15:
        x, y, rw, rh = cv2.boundingRect(cnt)
        pad = max(3, int(0.02 * max(rw, rh)))
        h, w = work.shape[:2]
        xa, ya = max(0, x - pad), max(0, y - pad)
        xb, yb = min(w, x + rw + pad), min(h, y + rh + pad)
        crop = work[ya:yb, xa:xb]
        out, alpha, _, amode, _ = _finalize_flat(crop, mode + "-aabb", 0.0)
        return out, alpha, 0.0, amode, []

    edge = _build_edge_mask(work, mode)
    # 微扩即可；过大易把邻票一角卷进透视矩形
    expand = 0.018 if "light" in mode else 0.012

    if abs(ang) < 0.35:
        hough = _hough_fine_angle(work)
        if abs(hough) >= 0.35:
            work = _rotate_small(work, hough)
            edge = _rotate_small_mask(edge, hough)
            ang = float(hough)
            body, mode = _stamp_mask(work)
            cnt2 = _largest_contour(body)
            if cnt2 is not None:
                ordered = _order_box_points(cv2.boxPoints(cv2.minAreaRect(cnt2)))

    # 一律黑边：浅底票最终靠 alpha 抠掉外圈，奶油填充会在齿缘留下假底色
    fill = (0, 0, 0)
    crop, edge_w, _M, corners = _warp_rgb_and_mask(work, edge, ordered, expand=expand, fill=fill)

    fine = _hough_fine_angle(crop)
    if 0.35 <= abs(fine) <= 3.0:
        crop = _rotate_small(crop, fine, fill=fill)
        edge_w = _rotate_small_mask(edge_w, fine)
        ang = float(ang) + float(fine)

    # 约定拍摄黑底：强制走 dark 抠图，避免 mode 误判成 light
    alpha_mode = "dark" if ("dark" in mode or _is_dark_scene(mode, _luma_chroma(crop)[0])) else mode
    alpha, core = _mask_to_alpha(crop, edge_w, alpha_mode)
    crop, alpha = _despill_black_fringe(crop, alpha, core)
    alpha = _lock_core_opaque(alpha, core)
    crop, alpha = _trim_by_alpha(crop, alpha)
    crop, alpha, rot = _upright_stamp(crop, alpha)
    if rot:
        ang = float(ang) + float(rot)
        corners = []
    return crop, alpha, float(ang), alpha_mode if "dark" in alpha_mode else mode, corners


def crop_region(
    rgb: np.ndarray, x1: float, y1: float, x2: float, y2: float, angle_hint: float = 0.0
) -> dict[str, Any]:
    h, w = rgb.shape[:2]
    bw, bh = max(1.0, x2 - x1), max(1.0, y2 - y1)
    # 多枚连拍时 pad 过大 = 邻票残片；只留齿孔余量
    pad = 0.018 * max(bw, bh)
    xa = max(0, int(np.floor(x1 - pad)))
    ya = max(0, int(np.floor(y1 - pad)))
    xb = min(w, int(np.ceil(x2 + pad)))
    yb = min(h, int(np.ceil(y2 + pad)))
    roi = rgb[ya:yb, xa:xb]
    crop, alpha, ang, mode, corners = refine_stamp_pair(roi, angle_hint=angle_hint)

    roi_area = max(1, (xb - xa) * (yb - ya))
    crop_area = int(crop.shape[0] * crop.shape[1])
    if crop_area > roi_area * 1.25 or crop_area < roi_area * 0.18:
        px = max(2, int(0.012 * max(bw, bh)))
        xa2 = max(0, int(x1) - px)
        ya2 = max(0, int(y1) - px)
        xb2 = min(w, int(x2) + px)
        yb2 = min(h, int(y2) + px)
        crop = rgb[ya2:yb2, xa2:xb2]
        ang = float(angle_hint or 0.0)
        mode = "dark-fallback" if _is_dark_scene("dark", _luma_chroma(crop)[0]) else "fallback-box"
        edge = _build_edge_mask(crop, mode)
        alpha, core = _mask_to_alpha(crop, edge, mode)
        crop, alpha = _despill_black_fringe(crop, alpha, core)
        alpha = _lock_core_opaque(alpha, core)
        crop, alpha = _trim_by_alpha(crop, alpha)
        corners = []

    corners_global = [[float(cx + xa), float(cy + ya)] for cx, cy in corners]
    binary = (alpha > 0).astype(np.uint8) * 255
    contour = _contour_points(alpha)
    quality = _quality_for_crop(crop, alpha, mode)
    conf = float(
        np.clip(
            0.55 * quality["edge_score"]
            + 0.35 * quality["blur_score"]
            + 0.10 * (1.0 if not quality["need_review"] else 0.4),
            0.05,
            0.99,
        )
    )

    return {
        "width": int(crop.shape[1]),
        "height": int(crop.shape[0]),
        "angleDeg": float(ang),
        "mode": mode,
        "bbox": [int(xa), int(ya), int(xb), int(yb)],
        "corners": corners_global,
        "contour": contour,
        "confidence": round(conf, 3),
        "needReview": bool(quality["need_review"]),
        "quality": {
            "edge_score": quality["edge_score"],
            "blur_score": quality["blur_score"],
            "cover": quality["cover"],
        },
        "mime": "image/jpeg",
        "data": _encode_jpeg(crop),
        "transparentMime": "image/png",
        "transparentData": _encode_png_rgba(crop, alpha),
        "maskMime": "image/png",
        "maskData": _encode_png_gray(binary),
    }


def crop_all_regions(rgb: np.ndarray, regions: list[dict[str, Any]]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for r in regions:
        try:
            out.append(
                crop_region(
                    rgb,
                    float(r["x1"]),
                    float(r["y1"]),
                    float(r["x2"]),
                    float(r["y2"]),
                    float(r.get("angleDeg") or 0.0),
                )
            )
        except Exception:
            continue
    return out
