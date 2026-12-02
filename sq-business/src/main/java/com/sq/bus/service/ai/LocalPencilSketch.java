package com.sq.bus.service.ai;

import java.awt.Color;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.image.BufferedImage;
import java.awt.image.ConvolveOp;
import java.awt.image.Kernel;

/**
 * 本地铅笔简笔画（免费、无 API）：灰度 + 反相模糊 + Color Dodge，偏日记速写感。
 */
public final class LocalPencilSketch {

    private LocalPencilSketch() {
    }

    public static BufferedImage sketch(BufferedImage src, int maxEdge) {
        if (src == null) {
            throw new IllegalArgumentException("图片为空");
        }
        BufferedImage scaled = scaleDown(src, Math.max(512, maxEdge));
        int w = scaled.getWidth();
        int h = scaled.getHeight();
        BufferedImage gray = new BufferedImage(w, h, BufferedImage.TYPE_BYTE_GRAY);
        Graphics2D g = gray.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
        g.drawImage(scaled, 0, 0, null);
        g.dispose();

        BufferedImage inverted = invert(gray);
        BufferedImage blurred = blur(inverted, 5);
        BufferedImage dodge = colorDodge(gray, blurred);
        return toSepiaSketch(dodge);
    }

    private static BufferedImage scaleDown(BufferedImage src, int maxEdge) {
        int w = src.getWidth();
        int h = src.getHeight();
        int edge = Math.max(w, h);
        if (edge <= maxEdge) {
            return src;
        }
        double s = maxEdge * 1.0 / edge;
        int nw = Math.max(1, (int) Math.round(w * s));
        int nh = Math.max(1, (int) Math.round(h * s));
        BufferedImage out = new BufferedImage(nw, nh, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = out.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
        g.drawImage(src, 0, 0, nw, nh, null);
        g.dispose();
        return out;
    }

    private static BufferedImage invert(BufferedImage gray) {
        int w = gray.getWidth();
        int h = gray.getHeight();
        BufferedImage out = new BufferedImage(w, h, BufferedImage.TYPE_BYTE_GRAY);
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int v = gray.getRaster().getSample(x, y, 0);
                out.getRaster().setSample(x, y, 0, 255 - v);
            }
        }
        return out;
    }

    private static BufferedImage blur(BufferedImage src, int radius) {
        int r = Math.max(1, radius);
        int size = r * 2 + 1;
        float[] data = new float[size * size];
        float sigma = r / 2f;
        float sum = 0f;
        for (int y = -r; y <= r; y++) {
            for (int x = -r; x <= r; x++) {
                float v = (float) Math.exp(-(x * x + y * y) / (2 * sigma * sigma));
                data[(y + r) * size + (x + r)] = v;
                sum += v;
            }
        }
        for (int i = 0; i < data.length; i++) {
            data[i] /= sum;
        }
        ConvolveOp op = new ConvolveOp(new Kernel(size, size, data), ConvolveOp.EDGE_NO_OP, null);
        BufferedImage tmp = new BufferedImage(src.getWidth(), src.getHeight(), BufferedImage.TYPE_BYTE_GRAY);
        return op.filter(src, tmp);
    }

    /** Color dodge: base / (255 - blend) */
    private static BufferedImage colorDodge(BufferedImage base, BufferedImage blend) {
        int w = base.getWidth();
        int h = base.getHeight();
        BufferedImage out = new BufferedImage(w, h, BufferedImage.TYPE_BYTE_GRAY);
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int b = base.getRaster().getSample(x, y, 0);
                int bl = blend.getRaster().getSample(x, y, 0);
                int v;
                if (bl >= 255) {
                    v = 255;
                } else {
                    v = Math.min(255, (b << 8) / (255 - bl + 1));
                }
                // 略提高对比，线条更像速写
                v = clamp((int) ((v - 128) * 1.25 + 128));
                out.getRaster().setSample(x, y, 0, v);
            }
        }
        return out;
    }

    private static BufferedImage toSepiaSketch(BufferedImage gray) {
        int w = gray.getWidth();
        int h = gray.getHeight();
        BufferedImage out = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int v = gray.getRaster().getSample(x, y, 0);
                // 近白保持白，深线偏棕墨
                if (v > 245) {
                    out.setRGB(x, y, 0xFFFFFF);
                } else {
                    int r = clamp((int) (v * 0.92));
                    int g = clamp((int) (v * 0.82));
                    int b = clamp((int) (v * 0.68));
                    out.setRGB(x, y, new Color(r, g, b).getRGB());
                }
            }
        }
        return out;
    }

    private static int clamp(int v) {
        return Math.max(0, Math.min(255, v));
    }
}
