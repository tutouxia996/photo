package com.sq.bus.service.ai;

import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.sq.bus.config.AlbumProperties;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;

import javax.net.ssl.SSLException;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * 通义万相图生图（wan2.5-i2i-preview），异步提交 + 轮询。
 * 优先：本地文件 → 百炼临时 OSS → 短 JSON；避免大 base64 触发 SSL 写失败。
 */
@Service
public class WanxiangImg2ImgClient {

    private static final Logger log = LoggerFactory.getLogger(WanxiangImg2ImgClient.class);

    private static final int MAX_TRANSIENT_RETRIES = 3;

    @Autowired
    private AlbumProperties albumProperties;

    public boolean isConfigured() {
        return StringUtils.isNotEmpty(resolveApiKey());
    }

    /** 未配置或仍是占位符时抛出可读错误 */
    public void requireConfigured() {
        ensureApiKeyReady();
    }

    /**
     * 图生图，返回生成面板 PNG/JPEG 字节。
     */
    public byte[] generatePanel(String imageDataUrl, String prompt, String size) {
        AlbumProperties.PhotoDrawConfig cfg = cfg();
        String neg = cfg == null ? null : cfg.getNegativePrompt();
        boolean extend = cfg == null || cfg.isPromptExtend();
        return generateImage(imageDataUrl, prompt, size, neg, extend);
    }

    /**
     * 推荐：本地参考图文件（会先上传百炼临时空间，再图生图）。
     */
    public byte[] generateFromFile(File imageFile, String prompt, String size,
                                   String negativePrompt, boolean promptExtend) {
        ensureApiKeyReady();
        if (imageFile == null || !imageFile.isFile()) {
            throw new ServiceException("参考图文件不存在");
        }
        if (StringUtils.isEmpty(prompt)) {
            throw new ServiceException("提示词为空");
        }
        AlbumProperties.PhotoDrawConfig cfg = cfg();
        String model = StringUtils.isEmpty(cfg.getModel()) ? "wan2.5-i2i-preview" : cfg.getModel().trim();
        try {
            String ossUrl = DashScopeTempUpload.upload(apiBase(), resolveApiKey(), model, imageFile);
            return generateWithImageRef(ossUrl, true, prompt, size, negativePrompt, promptExtend);
        } catch (ServiceException e) {
            throw e;
        } catch (Exception e) {
            log.warn("wanxiang generateFromFile failed: {}", e.getMessage());
            throw new ServiceException("万相图生图失败：" + friendlyNetworkTip(e));
        }
    }

    /**
     * 图生图（可覆盖反向提示词与 prompt_extend）。imageRef 可为 data URL 或 oss://。
     */
    public byte[] generateImage(String imageDataUrl, String prompt, String size,
                                String negativePrompt, boolean promptExtend) {
        ensureApiKeyReady();
        if (StringUtils.isEmpty(imageDataUrl)) {
            throw new ServiceException("参考图为空");
        }
        if (StringUtils.isEmpty(prompt)) {
            throw new ServiceException("提示词为空");
        }
        boolean oss = imageDataUrl.startsWith("oss://");
        return generateWithImageRef(imageDataUrl, oss, prompt, size, negativePrompt, promptExtend);
    }

    private byte[] generateWithImageRef(String imageRef, boolean resolveOss, String prompt, String size,
                                        String negativePrompt, boolean promptExtend) {
        AlbumProperties.PhotoDrawConfig cfg = cfg();
        String model = StringUtils.isEmpty(cfg.getModel()) ? "wan2.5-i2i-preview" : cfg.getModel().trim();
        String outputSize = StringUtils.isEmpty(size) ? "960*1280" : size.trim();

        JSONObject input = new JSONObject();
        input.put("prompt", prompt.trim());
        JSONArray images = new JSONArray();
        images.add(imageRef);
        input.put("images", images);
        if (StringUtils.isNotEmpty(negativePrompt)) {
            input.put("negative_prompt", negativePrompt.trim());
        }

        JSONObject parameters = new JSONObject();
        parameters.put("prompt_extend", promptExtend);
        parameters.put("n", 1);
        parameters.put("size", outputSize);

        JSONObject body = new JSONObject();
        body.put("model", model);
        body.put("input", input);
        body.put("parameters", parameters);

        String base = apiBase();
        String createUrl = base + "/services/aigc/image2image/image-synthesis";
        String json = body.toJSONString();
        Exception last = null;
        for (int attempt = 1; attempt <= MAX_TRANSIENT_RETRIES; attempt++) {
            try {
                JSONObject createResp = postJson(createUrl, resolveApiKey(), json,
                        cfg.getConnectTimeoutMs(), cfg.getReadTimeoutMs(), true, resolveOss);
                String taskId = extractTaskId(createResp);
                JSONObject done = pollTask(base, taskId, cfg);
                String imageUrl = extractImageUrl(done);
                return downloadBytes(imageUrl, cfg.getReadTimeoutMs());
            } catch (ServiceException e) {
                throw e;
            } catch (Exception e) {
                last = e;
                if (!isTransientNetwork(e) || attempt >= MAX_TRANSIENT_RETRIES) {
                    break;
                }
                log.warn("wanxiang img2img transient error attempt {}/{}: {}",
                        attempt, MAX_TRANSIENT_RETRIES, rootMessage(e));
                try {
                    Thread.sleep(800L * attempt);
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
        }
        String tip = friendlyNetworkTip(last);
        log.warn("wanxiang img2img failed: {}", tip);
        throw new ServiceException("万相图生图失败：" + tip);
    }

    private JSONObject pollTask(String base, String taskId, AlbumProperties.PhotoDrawConfig cfg) throws Exception {
        String url = base + "/tasks/" + taskId;
        int interval = Math.max(1000, cfg.getPollIntervalMs());
        int maxAttempts = Math.max(10, cfg.getMaxPollAttempts());
        for (int i = 0; i < maxAttempts; i++) {
            JSONObject resp = getJson(url, resolveApiKey(), cfg.getConnectTimeoutMs(), cfg.getReadTimeoutMs());
            JSONObject output = resp.getJSONObject("output");
            if (output == null) {
                throw new ServiceException("万相任务返回异常");
            }
            String status = output.getString("task_status");
            if ("SUCCEEDED".equalsIgnoreCase(status)) {
                return output;
            }
            if ("FAILED".equalsIgnoreCase(status) || "CANCELED".equalsIgnoreCase(status)) {
                String msg = output.getString("message");
                if (StringUtils.isEmpty(msg) && resp.containsKey("message")) {
                    msg = resp.getString("message");
                }
                throw new ServiceException("万相任务失败：" + (StringUtils.isEmpty(msg) ? status : msg));
            }
            Thread.sleep(interval);
        }
        throw new ServiceException("万相图生图超时，请稍后重试");
    }

    private static String extractTaskId(JSONObject resp) {
        if (resp == null) {
            throw new ServiceException("万相返回为空");
        }
        if (resp.containsKey("code") && !"null".equals(String.valueOf(resp.get("code")))) {
            String code = String.valueOf(resp.get("code"));
            if (!code.isEmpty() && !"200".equals(code)) {
                throw new ServiceException("万相提交失败：" + resp.getString("message"));
            }
        }
        JSONObject output = resp.getJSONObject("output");
        if (output == null) {
            throw new ServiceException("万相未返回 task_id");
        }
        String taskId = output.getString("task_id");
        if (StringUtils.isEmpty(taskId)) {
            throw new ServiceException("万相未返回 task_id");
        }
        return taskId.trim();
    }

    private static String extractImageUrl(JSONObject output) {
        JSONArray results = output.getJSONArray("results");
        if (results == null || results.isEmpty()) {
            throw new ServiceException("万相未返回生成图");
        }
        JSONObject first = results.getJSONObject(0);
        if (first == null) {
            throw new ServiceException("万相结果格式异常");
        }
        String url = first.getString("url");
        if (StringUtils.isEmpty(url)) {
            String code = first.getString("code");
            String msg = first.getString("message");
            throw new ServiceException("万相生成失败：" + (StringUtils.isEmpty(msg) ? code : msg));
        }
        return url.trim();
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

    private JSONObject postJson(String url, String apiKey, String jsonBody,
                                int connectTimeoutMs, int readTimeoutMs, boolean async,
                                boolean resolveOss) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setConnectTimeout(Math.max(3000, connectTimeoutMs));
        conn.setReadTimeout(Math.max(10000, readTimeoutMs));
        conn.setRequestMethod("POST");
        conn.setDoOutput(true);
        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");
        conn.setRequestProperty("Accept", "application/json");
        conn.setRequestProperty("Authorization", "Bearer " + apiKey);
        conn.setRequestProperty("Connection", "close");
        if (async) {
            conn.setRequestProperty("X-DashScope-Async", "enable");
        }
        if (resolveOss) {
            conn.setRequestProperty("X-DashScope-OssResourceResolve", "enable");
        }
        byte[] bytes = jsonBody.getBytes(StandardCharsets.UTF_8);
        conn.setFixedLengthStreamingMode(bytes.length);
        OutputStream os = conn.getOutputStream();
        int off = 0;
        final int chunk = 16 * 1024;
        while (off < bytes.length) {
            int len = Math.min(chunk, bytes.length - off);
            os.write(bytes, off, len);
            off += len;
        }
        os.flush();
        os.close();
        return readResponse(conn);
    }

    private JSONObject getJson(String url, String apiKey, int connectTimeoutMs, int readTimeoutMs) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setConnectTimeout(Math.max(3000, connectTimeoutMs));
        conn.setReadTimeout(Math.max(10000, readTimeoutMs));
        conn.setRequestMethod("GET");
        conn.setRequestProperty("Accept", "application/json");
        conn.setRequestProperty("Authorization", "Bearer " + apiKey);
        conn.setRequestProperty("Connection", "close");
        return readResponse(conn);
    }

    private JSONObject readResponse(HttpURLConnection conn) throws Exception {
        int code = conn.getResponseCode();
        InputStream stream = code >= 400 ? conn.getErrorStream() : conn.getInputStream();
        if (stream == null) {
            conn.disconnect();
            throw new ServiceException("万相接口无响应体 HTTP " + code);
        }
        BufferedReader reader = new BufferedReader(new InputStreamReader(stream, StandardCharsets.UTF_8));
        StringBuilder sb = new StringBuilder();
        String line;
        while ((line = reader.readLine()) != null) {
            sb.append(line);
        }
        reader.close();
        conn.disconnect();
        JSONObject resp = JSONObject.parseObject(sb.toString());
        if (code >= 400) {
            String msg = resp == null ? sb.toString() : resp.getString("message");
            if (StringUtils.isEmpty(msg) && resp != null && resp.containsKey("error")) {
                msg = String.valueOf(resp.get("error"));
            }
            throw new ServiceException("万相接口 HTTP " + code + "：" + msg);
        }
        return resp;
    }

    private static boolean isTransientNetwork(Throwable e) {
        Throwable t = e;
        while (t != null) {
            if (t instanceof SSLException
                    || t instanceof SocketException
                    || t instanceof SocketTimeoutException) {
                return true;
            }
            String m = t.getMessage();
            if (m != null) {
                String lower = m.toLowerCase();
                if (lower.contains("connection reset")
                        || lower.contains("connection has been shutdown")
                        || lower.contains("broken pipe")
                        || lower.contains("error writing request body")
                        || lower.contains("ssl")
                        || lower.contains("timed out")
                        || lower.contains("unexpected end of stream")) {
                    return true;
                }
            }
            t = t.getCause();
        }
        return false;
    }

    private static String rootMessage(Throwable e) {
        if (e == null) {
            return "unknown";
        }
        Throwable t = e;
        while (t.getCause() != null && t.getCause() != t) {
            t = t.getCause();
        }
        String msg = t.getMessage();
        return StringUtils.isEmpty(msg) ? t.getClass().getSimpleName() : msg;
    }

    private static String friendlyNetworkTip(Throwable e) {
        String root = rootMessage(e);
        if (isTransientNetwork(e)) {
            return root + "（网络写中断；若反复出现请检查到 dashscope.aliyuncs.com / OSS 的连通性）";
        }
        return root;
    }

    private String resolveApiKey() {
        AlbumProperties.PhotoDrawConfig cfg = cfg();
        String fromDraw = sanitizeApiKey(cfg == null ? null : cfg.getApiKey());
        if (StringUtils.isNotEmpty(fromDraw)) {
            return fromDraw;
        }
        AlbumProperties.AiLandmarkConfig ai = albumProperties.getAiLandmark();
        String fromAi = sanitizeApiKey(ai == null ? null : ai.getApiKey());
        if (StringUtils.isNotEmpty(fromAi)) {
            return fromAi;
        }
        return "";
    }

    /** 过滤 example 占位符，避免把「请填写…」当成真 Key 打到百炼 → 401 */
    private static String sanitizeApiKey(String raw) {
        if (raw == null) {
            return "";
        }
        String k = raw.trim();
        if (k.isEmpty()) {
            return "";
        }
        if (k.contains("请填写") || k.contains("your_") || k.contains("changeme")
                || k.contains("xxxx") || k.contains("XXXX") || k.equals("sk-xxx")) {
            return "";
        }
        return k;
    }

    public void ensureApiKeyReady() {
        if (StringUtils.isEmpty(resolveApiKey())) {
            throw new ServiceException(
                    "未配置有效的通义 DashScope API Key：请在 application-local.yml 填写 album.photoDraw.apiKey 或 album.aiLandmark.apiKey（以 sk- 开头，勿留「请填写…」占位符），或设置环境变量 AI_LANDMARK_API_KEY 后重启");
        }
    }

    private String apiBase() {
        AlbumProperties.PhotoDrawConfig cfg = cfg();
        String base = cfg == null ? "" : trim(cfg.getBaseUrl());
        if (StringUtils.isEmpty(base)) {
            base = "https://dashscope.aliyuncs.com/api/v1";
        }
        if (base.endsWith("/")) {
            base = base.substring(0, base.length() - 1);
        }
        return base;
    }

    private AlbumProperties.PhotoDrawConfig cfg() {
        return albumProperties == null ? null : albumProperties.getPhotoDraw();
    }

    private static String trim(String s) {
        return s == null ? "" : s.trim();
    }
}
