package com.sq.bus.service.impl;

import com.sq.bus.config.AlbumProperties;
import com.sq.bus.constants.AlbumDeleted;
import com.sq.bus.domain.BizPhoto;
import com.sq.bus.domain.vo.JournalSketchRequest;
import com.sq.bus.service.IBizPhotoService;
import com.sq.bus.service.IJournalSketchService;
import com.sq.bus.service.ai.LocalPencilSketch;
import com.sq.bus.service.ai.SiliconFlowImg2ImgClient;
import com.sq.bus.service.draw.PhotoDrawCompositor;
import com.sq.bus.utils.ImageEncodeUtils;
import com.sq.bus.utils.ImageMattingUtils;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;

import java.awt.image.BufferedImage;
import java.io.File;
import java.text.SimpleDateFormat;
import java.util.Arrays;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

@Service
public class JournalSketchServiceImpl implements IJournalSketchService {

    private static final Logger log = LoggerFactory.getLogger(JournalSketchServiceImpl.class);

    private static final List<String> ALLOWED_SIZES = Arrays.asList(
            "768*768", "1024*1024", "1280*1280", "960*1280", "1280*960", "720*1280", "1280*720");

    @Autowired
    private IBizPhotoService photoService;

    @Autowired
    private SiliconFlowImg2ImgClient siliconFlowClient;

    @Autowired
    private AlbumProperties albumProperties;

    @Override
    public Map<String, Object> defaults() {
        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        AlbumProperties.PhotoDrawConfig drawCfg = drawCfg();
        Map<String, Object> data = new LinkedHashMap<String, Object>();
        data.put("provider", normalizeProvider(cfg.getProvider()));
        data.put("providers", Arrays.asList(
                mapOf("id", "local", "label", "本地铅笔（免费，基于原图）"),
                mapOf("id", "siliconflow", "label", "硅基流动 Kolors（免费图生图）")
        ));
        data.put("prompt", cfg.getPrompt());
        data.put("negativePrompt", StringUtils.isEmpty(cfg.getNegativePrompt())
                ? drawCfg.getNegativePrompt()
                : cfg.getNegativePrompt());
        data.put("size", StringUtils.isEmpty(cfg.getSize()) ? "1024*1024" : cfg.getSize());
        data.put("sizes", ALLOWED_SIZES);
        return data;
    }

    @Override
    public Map<String, Object> sketchPhoto(Long photoId, JournalSketchRequest request, String operator) {
        ensureEnabled();
        BizPhoto source = photoService.getById(photoId);
        if (source == null || source.getDeleted() == null || source.getDeleted() != AlbumDeleted.NORMAL) {
            throw new ServiceException("照片不存在");
        }
        if (source.getFileType() != null && source.getFileType() == 2) {
            throw new ServiceException("视频无法转为简笔画，请选择图片");
        }
        File originFile = resolveFile(source);
        if (originFile == null) {
            throw new ServiceException("找不到原图文件");
        }

        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        AlbumProperties.PhotoDrawConfig drawCfg = drawCfg();
        String provider = resolveProvider(request, cfg);
        String size = resolveSize(request, cfg);
        String prompt = resolvePrompt(request, cfg);
        String negative = resolveNegative(request, cfg, drawCfg);
        int[] wh = parseSize(size);

        if ("siliconflow".equals(provider)) {
            siliconFlowClient.requireConfigured();
        }

        try {
            BufferedImage generated;
            if ("local".equals(provider)) {
                BufferedImage original = PhotoDrawCompositor.readImage(originFile);
                generated = LocalPencilSketch.sketch(original, Math.max(wh[0], wh[1]));
                log.info("journal sketch local photoId={} {}x{}", source.getPhotoId(),
                        generated.getWidth(), generated.getHeight());
            } else if ("siliconflow".equals(provider)) {
                byte[] raw = siliconFlowClient.generateFromFile(originFile, prompt, negative, size);
                generated = PhotoDrawCompositor.readImage(raw);
                log.info("journal sketch siliconflow photoId={} bytes={}", source.getPhotoId(), raw.length);
            } else {
                throw new ServiceException("未知简笔画通道：" + provider);
            }

            // local 已是白底速写；云端结果再抠白底
            BufferedImage sticker = "local".equals(provider)
                    ? ImageMattingUtils.removeNearWhiteBackground(
                    generated, Math.max(245, cfg.getWhiteThreshold()), cfg.getEdgeSoftness(),
                    cfg.isCrop(), cfg.getCropPadding())
                    : ImageMattingUtils.removeNearWhiteBackground(
                    generated, cfg.getWhiteThreshold(), cfg.getEdgeSoftness(),
                    cfg.isCrop(), cfg.getCropPadding());

            Date now = new Date();
            String datePath = new SimpleDateFormat("yyyy/MM/dd").format(now);
            File dir = new File(albumProperties.getUploadPath(), "journal-sketch/" + datePath);
            if (!dir.exists() && !dir.mkdirs()) {
                throw new ServiceException("无法创建贴纸目录");
            }
            String baseName = "js_" + source.getPhotoId() + "_" + System.currentTimeMillis() + ".png";
            File dest = new File(dir, baseName);
            ImageEncodeUtils.writePng(sticker, dest);

            String rel = "journal-sketch/" + datePath + "/" + baseName;
            String fileUrl = "/album/files/upload/" + rel;
            log.info("journal sketch ok provider={} photoId={} -> {} {}x{} by={}",
                    provider, source.getPhotoId(), fileUrl, sticker.getWidth(), sticker.getHeight(), operator);

            Map<String, Object> result = new LinkedHashMap<String, Object>();
            result.put("kind", "sketch");
            result.put("provider", provider);
            result.put("src", fileUrl);
            result.put("thumbSrc", fileUrl);
            result.put("width", sticker.getWidth());
            result.put("height", sticker.getHeight());
            result.put("aspect", sticker.getHeight() > 0
                    ? (sticker.getWidth() * 1.0 / sticker.getHeight())
                    : 1.0);
            result.put("fileName", "sketch-" + safeStem(source.getFileName()) + ".png");
            result.put("sourcePhotoId", source.getPhotoId());
            return result;
        } catch (ServiceException e) {
            throw e;
        } catch (Exception e) {
            log.warn("journal sketch failed photoId={}: {}", photoId, e.getMessage());
            throw new ServiceException("日记简笔画失败：" + e.getMessage());
        }
    }

    private String resolveProvider(JournalSketchRequest request, AlbumProperties.JournalSketchConfig cfg) {
        if (request != null && StringUtils.isNotEmpty(request.getProvider())) {
            return normalizeProvider(request.getProvider());
        }
        return normalizeProvider(cfg.getProvider());
    }

    private static String normalizeProvider(String raw) {
        String p = raw == null ? "" : raw.trim().toLowerCase(Locale.ROOT);
        if ("siliconflow".equals(p) || "kolors".equals(p) || "sf".equals(p)
                || "pollinations".equals(p) || "pollination".equals(p)
                || "wanxiang".equals(p) || "dashscope".equals(p) || "qwen".equals(p)) {
            return "siliconflow";
        }
        return "local";
    }

    private static int[] parseSize(String size) {
        String s = size == null ? "1024*1024" : size.trim().replace('x', '*').replace('X', '*').replace('×', '*');
        String[] parts = s.split("\\*");
        int w = 1024;
        int h = 1024;
        try {
            if (parts.length >= 2) {
                w = Integer.parseInt(parts[0].trim());
                h = Integer.parseInt(parts[1].trim());
            }
        } catch (Exception ignored) {
            // keep default
        }
        return new int[]{Math.max(256, w), Math.max(256, h)};
    }

    private String resolveSize(JournalSketchRequest request, AlbumProperties.JournalSketchConfig cfg) {
        String size = request != null && StringUtils.isNotEmpty(request.getSize())
                ? request.getSize().trim()
                : (StringUtils.isEmpty(cfg.getSize()) ? "1024*1024" : cfg.getSize().trim());
        size = size.replace('x', '*').replace('X', '*').replace('×', '*');
        if (!ALLOWED_SIZES.contains(size) && !size.matches("\\d{3,4}\\*\\d{3,4}")) {
            throw new ServiceException("无效输出尺寸，请使用如 1024*1024");
        }
        return size;
    }

    private String resolvePrompt(JournalSketchRequest request, AlbumProperties.JournalSketchConfig cfg) {
        if (request != null && StringUtils.isNotEmpty(request.getPrompt())) {
            String p = request.getPrompt().trim();
            if (p.length() > 1200) {
                throw new ServiceException("提示词过长（最多 1200 字）");
            }
            return p;
        }
        return StringUtils.isEmpty(cfg.getPrompt())
                ? "hand-drawn field journal pencil sketch, monochrome, pure white background, subject only"
                : cfg.getPrompt().trim();
    }

    private String resolveNegative(JournalSketchRequest request, AlbumProperties.JournalSketchConfig cfg,
                                   AlbumProperties.PhotoDrawConfig drawCfg) {
        if (request != null && StringUtils.isNotEmpty(request.getNegativePrompt())) {
            String n = request.getNegativePrompt().trim();
            if (n.length() > 800) {
                throw new ServiceException("反向提示词过长（最多 800 字）");
            }
            return n;
        }
        return StringUtils.isEmpty(cfg.getNegativePrompt())
                ? drawCfg.getNegativePrompt()
                : cfg.getNegativePrompt().trim();
    }

    private void ensureEnabled() {
        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        if (cfg != null && !cfg.isEnabled()) {
            throw new ServiceException("日记简笔画未启用（album.journalSketch.enabled=false）");
        }
    }

    private AlbumProperties.JournalSketchConfig sketchCfg() {
        return albumProperties == null || albumProperties.getJournalSketch() == null
                ? new AlbumProperties.JournalSketchConfig()
                : albumProperties.getJournalSketch();
    }

    private AlbumProperties.PhotoDrawConfig drawCfg() {
        return albumProperties == null || albumProperties.getPhotoDraw() == null
                ? new AlbumProperties.PhotoDrawConfig()
                : albumProperties.getPhotoDraw();
    }

    private File resolveFile(BizPhoto photo) {
        if (photo == null || StringUtils.isEmpty(photo.getFilePath())) {
            return null;
        }
        File f = new File(photo.getFilePath());
        return f.exists() && f.isFile() ? f : null;
    }

    private static String safeStem(String name) {
        if (name == null) {
            return "photo";
        }
        int idx = name.lastIndexOf('.');
        String stem = idx > 0 ? name.substring(0, idx) : name;
        if (stem.length() > 40) {
            stem = stem.substring(0, 40);
        }
        return stem.replaceAll("[\\\\/:*?\"<>|]", "_");
    }

    private static Map<String, Object> mapOf(String k1, Object v1, String k2, Object v2) {
        Map<String, Object> m = new LinkedHashMap<String, Object>();
        m.put(k1, v1);
        m.put(k2, v2);
        return m;
    }
}
