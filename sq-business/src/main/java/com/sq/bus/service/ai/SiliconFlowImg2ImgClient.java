package com.sq.bus.service.ai;

import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.sq.bus.config.AlbumProperties;
import com.sq.bus.utils.ImageEncodeUtils;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.Locale;

/**
 * 硅基流动图生图：默认 Kwai-Kolors/Kolors（官方标免费，支持参考图 image）。
 * POST https://api.siliconflow.cn/v1/images/generations
 */
@Service
public class SiliconFlowImg2ImgClient {

    private static final Logger log = LoggerFactory.getLogger(SiliconFlowImg2ImgClient.class);

    @Autowired
    private AlbumProperties albumProperties;

    public boolean isConfigured() {
        return StringUtils.isNotEmpty(resolveApiKey());
    }

    public void requireConfigured() {
        if (!isConfigured()) {
            throw new ServiceException(
                    "未配置硅基流动 API Key：请在 application-local.yml 填写 album.journalSketch.siliconflowApiKey（https://cloud.siliconflow.cn 免费注册）");
        }
    }

    /**
     * @param imageFile 参考图
     * @param prompt    正向提示词
     * @param negative  反向提示词（可空）
     * @param sizeWxH   如 1024*1024 / 1024x1024
     */
    public byte[] generateFromFile(File imageFile, String prompt, String negative, String sizeWxH) {
        requireConfigured();
        if (imageFile == null || !imageFile.isFile()) {
            throw new ServiceException("参考图不存在");
        }
        if (StringUtils.isEmpty(prompt)) {
            throw new ServiceException("提示词为空");
        }
        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        String model = StringUtils.isEmpty(cfg.getSiliconflowModel())
                ? "Kwai-Kolors/Kolors"
                : cfg.getSiliconflowModel().trim();
        int maxEdge = cfg.getMaxInputEdge() > 0 ? cfg.getMaxInputEdge() : 896;
        float q = cfg.getInputJpegQuality() > 0 ? cfg.getInputJpegQuality() : 0.72f;

        try {
            File tmp = File.createTempFile("sf-i2i-", ".jpg");
            try {
                ImageEncodeUtils.writeResizedJpeg(imageFile, tmp, maxEdge, q);
                byte[] jpeg = java.nio.file.Files.readAllBytes(tmp.toPath());
                String dataUrl = "data:image/jpeg;base64," + Base64.getEncoder().encodeToString(jpeg);
                return generate(model, prompt, negative, dataUrl, toSfSize(sizeWxH));
            } finally {
                if (!tmp.delete()) {
                    tmp.deleteOnExit();
                }
            }
        } catch (ServiceException e) {
            throw e;
        } catch (Exception e) {
            log.warn("siliconflow img2img failed: {}", e.getMessage());
            throw new ServiceException("硅基流动图生图失败：" + e.getMessage());
        }
    }

    private byte[] generate(String model, String prompt, String negative, String imageDataUrl, String imageSize)
            throws Exception {
        JSONObject body = new JSONObject();
        body.put("model", model);
        body.put("prompt", prompt.trim());
        body.put("image", imageDataUrl);
        body.put("image_size", imageSize);
        body.put("batch_size", 1);
        body.put("num_inference_steps", 28);
        body.put("guidance_scale", 7.5);
        if (StringUtils.isNotEmpty(negative)) {
            body.put("negative_prompt", negative.trim());
        }

        String url = apiBase() + "/images/generations";
        JSONObject resp = postJson(url, resolveApiKey(), body.toJSONString(), 20000, 180000);
        String imageUrl = extractImageUrl(resp);
        return downloadBytes(imageUrl, 120000);
    }

    private static String extractImageUrl(JSONObject resp) {
        if (resp == null) {
            throw new ServiceException("硅基流动返回为空");
        }
        JSONArray images = resp.getJSONArray("images");
        if (images != null && !images.isEmpty()) {
            JSONObject first = images.getJSONObject(0);
            if (first != null && StringUtils.isNotEmpty(first.getString("url"))) {
                return first.getString("url").trim();
            }
        }
        JSONArray data = resp.getJSONArray("data");
        if (data != null && !data.isEmpty()) {
            JSONObject first = data.getJSONObject(0);
            if (first != null && StringUtils.isNotEmpty(first.getString("url"))) {
                return first.getString("url").trim();
            }
        }
        String msg = resp.getString("message");
        if (StringUtils.isEmpty(msg)) {
            msg = String.valueOf(resp.get("error"));
        }
        throw new ServiceException("硅基流动未返回图片：" + msg);
    }

    private JSONObject postJson(String url, String apiKey, String jsonBody,
                                int connectTimeoutMs, int readTimeoutMs) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setConnectTimeout(Math.max(3000, connectTimeoutMs));
        conn.setReadTimeout(Math.max(30000, readTimeoutMs));
        conn.setRequestMethod("POST");
        conn.setDoOutput(true);
        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");
        conn.setRequestProperty("Accept", "application/json");
        conn.setRequestProperty("Authorization", "Bearer " + apiKey);
        conn.setRequestProperty("Connection", "close");
        // 关闭显式水印（隐式水印仍可能存在）；下游日记贴纸自行展示
        conn.setRequestProperty("X-Enable-Watermark", "0");
        byte[] bytes = jsonBody.getBytes(StandardCharsets.UTF_8);
        conn.setFixedLengthStreamingMode(bytes.length);
        OutputStream os = conn.getOutputStream();
        int off = 0;
        while (off < bytes.length) {
            int n = Math.min(16 * 1024, bytes.length - off);
            os.write(bytes, off, n);
            off += n;
        }
        os.flush();
        os.close();

        int code = conn.getResponseCode();
        InputStream stream = code >= 400 ? conn.getErrorStream() : conn.getInputStream();
        String text = readAll(stream);
        conn.disconnect();
        JSONObject resp = JSONObject.parseObject(text);
        if (code >= 400) {
            String msg = resp == null ? text : resp.getString("message");
            if (StringUtils.isEmpty(msg) && resp != null) {
                msg = String.valueOf(resp.get("error"));
            }
            if (code == 403) {
                throw new ServiceException("硅基流动 403：可能需要实名认证后再用 Kolors");
            }
            if (code == 429) {
                throw new ServiceException("硅基流动限流：免费约 2 张/分钟，请稍后再试");
            }
            throw new ServiceException("硅基流动 HTTP " + code + "：" + msg);
        }
        return resp;
    }

    private byte[] downloadBytes(String imageUrl, int readTimeoutMs) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(imageUrl).openConnection();
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(Math.max(30000, readTimeoutMs));
        conn.setRequestMethod("GET");
        int code = conn.getResponseCode();
        InputStream in = code >= 400 ? conn.getErrorStream() : conn.getInputStream();
        if (in == null) {
            throw new ServiceException("下载生成图失败 HTTP " + code);
        }
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) >= 0) {
            bos.write(buf, 0, n);
        }
        in.close();
        conn.disconnect();
        if (code >= 400) {
            throw new ServiceException("下载生成图失败 HTTP " + code);
        }
        return bos.toByteArray();
    }

    private static String readAll(InputStream in) throws Exception {
        if (in == null) {
            return "";
        }
        BufferedReader reader = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
        StringBuilder sb = new StringBuilder();
        String line;
        while ((line = reader.readLine()) != null) {
            sb.append(line);
        }
        reader.close();
        return sb.toString();
    }

    private static String toSfSize(String sizeWxH) {
        if (StringUtils.isEmpty(sizeWxH)) {
            return "1024x1024";
        }
        String s = sizeWxH.trim().toLowerCase(Locale.ROOT)
                .replace('*', 'x').replace('×', 'x');
        if (!s.matches("\\d{3,4}x\\d{3,4}")) {
            return "1024x1024";
        }
        // Kolors 推荐尺寸；过大则压到接近推荐
        String[] p = s.split("x");
        int w = Integer.parseInt(p[0]);
        int h = Integer.parseInt(p[1]);
        if (w > 1280 || h > 1440) {
            double scale = Math.min(1280.0 / w, 1280.0 / h);
            w = Math.max(512, (int) (w * scale));
            h = Math.max(512, (int) (h * scale));
            s = w + "x" + h;
        }
        return s;
    }

    private String resolveApiKey() {
        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        if (cfg != null && StringUtils.isNotEmpty(cfg.getSiliconflowApiKey())) {
            String k = cfg.getSiliconflowApiKey().trim();
            if (k.contains("请填写") || k.contains("your_")) {
                return "";
            }
            return k;
        }
        return "";
    }

    private String apiBase() {
        AlbumProperties.JournalSketchConfig cfg = sketchCfg();
        String base = cfg == null || StringUtils.isEmpty(cfg.getSiliconflowBaseUrl())
                ? "https://api.siliconflow.cn/v1"
                : cfg.getSiliconflowBaseUrl().trim();
        while (base.endsWith("/")) {
            base = base.substring(0, base.length() - 1);
        }
        return base;
    }

    private AlbumProperties.JournalSketchConfig sketchCfg() {
        return albumProperties == null ? null : albumProperties.getJournalSketch();
    }
}
