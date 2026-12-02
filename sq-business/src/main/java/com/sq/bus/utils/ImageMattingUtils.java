package com.sq.bus.utils;

import java.awt.image.BufferedImage;

/**
 * 近白底抠图：把接近白色的像素打成透明，供日记贴纸使用。
 */
public final class ImageMattingUtils {

    private ImageMattingUtils() {
    }

    /**
     * @param src          源图（任意类型）
     * @param whiteThreshold 亮度 ≥ 该值视为背景（0-255）
     * @param edgeSoftness   边缘软化带宽（亮度）
     * @param crop           是否裁到不透明包围盒
     * @param cropPadding    裁切外边距
     */
    public static BufferedImage removeNearWhiteBackground(BufferedImage src,
                                                          int whiteThreshold,
                                                          float edgeSoftness,
                                                          boolean crop,
                                                          int cropPadding) {
        if (src == null) {
            throw new IllegalArgumentException("图片为空");
        }
        int w = src.getWidth();
        int h = src.getHeight();
        int thr = clamp(whiteThreshold, 1, 255);
        float soft = Math.max(1f, edgeSoftness);

        BufferedImage out = new BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB);
        int minX = w;
        int minY = h;
        int maxX = -1;
        int maxY = -1;

        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int rgb = src.getRGB(x, y);
                int a = (rgb >>> 24) & 0xff;
                int r = (rgb >>> 16) & 0xff;
                int g = (rgb >>> 8) & 0xff;
                int b = rgb & 0xff;
                // 偏白检测：既看亮度也看最小通道，避免浅灰线被误杀
                int luma = (r * 30 + g * 59 + b * 11) / 100;
                int minC = Math.min(r, Math.min(g, b));
                int score = Math.max(luma, minC);
                int alpha;
                if (score >= thr) {
                    alpha = 0;
                } else if (score <= thr - soft) {
                    alpha = a == 0 ? 255 : a;
                } else {
                    float t = (thr - score) / soft;
                    alpha = Math.round(t * (a == 0 ? 255 : a));
                }
                alpha = clamp(alpha, 0, 255);
                int argb = (alpha << 24) | (r << 16) | (g << 8) | b;
                out.setRGB(x, y, argb);
                if (alpha > 12) {
                    if (x < minX) minX = x;
                    if (y < minY) minY = y;
                    if (x > maxX) maxX = x;
                    if (y > maxY) maxY = y;
                }
            }
        }

        if (!crop || maxX < minX || maxY < minY) {
            return out;
        }
        int pad = Math.max(0, cropPadding);
        int x0 = Math.max(0, minX - pad);
        int y0 = Math.max(0, minY - pad);
        int x1 = Math.min(w - 1, maxX + pad);
        int y1 = Math.min(h - 1, maxY + pad);
        int cw = x1 - x0 + 1;
        int ch = y1 - y0 + 1;
        if (cw >= w && ch >= h) {
            return out;
        }
        BufferedImage cropped = new BufferedImage(cw, ch, BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < ch; y++) {
            for (int x = 0; x < cw; x++) {
                cropped.setRGB(x, y, out.getRGB(x0 + x, y0 + y));
            }
        }
        return cropped;
    }

    private static int clamp(int v, int lo, int hi) {
        return Math.max(lo, Math.min(hi, v));
    }
}
