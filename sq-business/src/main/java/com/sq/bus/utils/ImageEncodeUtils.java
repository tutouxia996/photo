package com.sq.bus.utils;

import net.coobird.thumbnailator.Thumbnails;

import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.ImageOutputStream;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.util.Base64;
import java.util.Iterator;

/**
 * 送检万相前的图片编码。
 */
public final class ImageEncodeUtils {

    private ImageEncodeUtils() {
    }

    public static String toDataUrlJpeg(File file, int maxEdge) throws Exception {
        return toDataUrlJpeg(file, maxEdge, 0.88f);
    }

    /**
     * @param quality JPEG 质量 0~1；网络不稳时建议 0.70~0.80，减小 base64 体积避免 SSL 写中断
     */
    public static String toDataUrlJpeg(File file, int maxEdge, float quality) throws Exception {
        if (file == null || !file.exists()) {
            throw new IllegalArgumentException("图片不存在");
        }
        int edge = Math.max(256, maxEdge);
        float q = quality <= 0 ? 0.88f : Math.min(0.95f, quality);
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        Thumbnails.of(file)
                .size(edge, edge)
                .keepAspectRatio(true)
                .outputFormat("jpg")
                .outputQuality(q)
                .toOutputStream(bos);
        // 过大则再压一档，降低万相提交时 Connection reset 概率
        byte[] raw = bos.toByteArray();
        final int softLimit = 900 * 1024;
        if (raw.length > softLimit && edge > 640) {
            int nextEdge = Math.max(640, (int) (edge * 0.75));
            float nextQ = Math.max(0.55f, q - 0.12f);
            if (nextEdge < edge || nextQ < q - 0.01f) {
                return toDataUrlJpeg(file, nextEdge, nextQ);
            }
        }
        String b64 = Base64.getEncoder().encodeToString(raw);
        return "data:image/jpeg;base64," + b64;
    }

    /**
     * 缩放后写 JPEG 到目标文件（供百炼临时上传，避免 base64 进 JSON）。
     */
    public static void writeResizedJpeg(File src, File dest, int maxEdge, float quality) throws Exception {
        if (src == null || !src.exists()) {
            throw new IllegalArgumentException("图片不存在");
        }
        if (dest == null) {
            throw new IllegalArgumentException("目标文件为空");
        }
        File parent = dest.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        int edge = Math.max(256, maxEdge);
        float q = quality <= 0 ? 0.72f : Math.min(0.92f, quality);
        Thumbnails.of(src)
                .size(edge, edge)
                .keepAspectRatio(true)
                .outputFormat("jpg")
                .outputQuality(q)
                .toFile(dest);
        // 仍过大则再压
        if (dest.length() > 900L * 1024 && edge > 640) {
            int nextEdge = Math.max(640, (int) (edge * 0.75));
            float nextQ = Math.max(0.55f, q - 0.12f);
            Thumbnails.of(src)
                    .size(nextEdge, nextEdge)
                    .keepAspectRatio(true)
                    .outputFormat("jpg")
                    .outputQuality(nextQ)
                    .toFile(dest);
        }
    }

    /** 透明 PNG 落盘（日记简笔画贴纸） */
    public static void writePng(BufferedImage image, File dest) throws Exception {
        if (image == null || dest == null) {
            throw new IllegalArgumentException("图片或目标文件为空");
        }
        File parent = dest.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        if (!ImageIO.write(image, "png", dest)) {
            throw new IllegalStateException("无法写入 PNG");
        }
    }

    /** 高画质 JPEG 落盘，quality 建议 0.90~0.98 */
    public static void writeJpeg(BufferedImage image, File dest, float quality) throws Exception {
        if (image == null || dest == null) {
            throw new IllegalArgumentException("图片或目标文件为空");
        }
        File parent = dest.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        float q = quality <= 0 ? 0.95f : Math.min(1f, quality);
        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName("jpg");
        if (!writers.hasNext()) {
            ImageIO.write(image, "jpg", dest);
            return;
        }
        ImageWriter writer = writers.next();
        ImageWriteParam param = writer.getDefaultWriteParam();
        if (param.canWriteCompressed()) {
            param.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
            param.setCompressionQuality(q);
        }
        try (FileOutputStream fos = new FileOutputStream(dest);
             ImageOutputStream ios = ImageIO.createImageOutputStream(fos)) {
            writer.setOutput(ios);
            writer.write(null, new IIOImage(image, null, null), param);
        } finally {
            writer.dispose();
        }
    }
}
