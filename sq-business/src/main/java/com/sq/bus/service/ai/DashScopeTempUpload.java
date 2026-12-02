package com.sq.bus.service.ai;

import com.alibaba.fastjson2.JSONObject;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;

/**
 * 百炼临时文件上传：本地图 → oss:// 临时 URL（48h），避免图生图 JSON 塞大 base64。
 * 文档：https://help.aliyun.com/zh/model-studio/get-temporary-file-url
 */
public final class DashScopeTempUpload {

    private static final Logger log = LoggerFactory.getLogger(DashScopeTempUpload.class);

    private DashScopeTempUpload() {
    }

    /**
     * @param apiBase 如 https://dashscope.aliyuncs.com/api/v1
     * @param model   须与后续调用模型一致，如 wan2.5-i2i-preview
     * @return oss://... 临时地址
     */
    public static String upload(String apiBase, String apiKey, String model, File file) throws Exception {
        if (file == null || !file.isFile()) {
            throw new ServiceException("待上传文件不存在");
        }
        if (StringUtils.isEmpty(apiKey) || StringUtils.isEmpty(model)) {
            throw new ServiceException("临时上传缺少 apiKey 或 model");
        }
        JSONObject policy = getPolicy(apiBase, apiKey, model);
        String host = policy.getString("upload_host");
        String dir = policy.getString("upload_dir");
        String accessKeyId = policy.getString("oss_access_key_id");
        String signature = policy.getString("signature");
        String policyStr = policy.getString("policy");
        String acl = policy.getString("x_oss_object_acl");
        String forbid = policy.getString("x_oss_forbid_overwrite");
        if (StringUtils.isEmpty(host) || StringUtils.isEmpty(dir) || StringUtils.isEmpty(accessKeyId)) {
            throw new ServiceException("百炼上传凭证不完整");
        }
        String safeName = sanitizeFileName(file.getName());
        String key = dir + "/" + safeName;
        postMultipart(host, accessKeyId, signature, policyStr, acl, forbid, key, file, safeName);
        String ossUrl = "oss://" + key;
        log.info("dashscope temp upload ok {} bytes -> {}", file.length(), ossUrl);
        return ossUrl;
    }

    private static JSONObject getPolicy(String apiBase, String apiKey, String model) throws Exception {
        String base = trimSlash(apiBase);
        String url = base + "/uploads?action=getPolicy&model=" + URLEncoder.encode(model, "UTF-8");
        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(30000);
        conn.setRequestMethod("GET");
        conn.setRequestProperty("Authorization", "Bearer " + apiKey);
        conn.setRequestProperty("Accept", "application/json");
        conn.setRequestProperty("Connection", "close");
        int code = conn.getResponseCode();
        String body = readAll(code >= 400 ? conn.getErrorStream() : conn.getInputStream());
        conn.disconnect();
        JSONObject resp = JSONObject.parseObject(body);
        if (code >= 400) {
            String msg = resp == null ? body : resp.getString("message");
            throw new ServiceException("获取百炼上传凭证失败 HTTP " + code + "：" + msg);
        }
        JSONObject data = resp == null ? null : resp.getJSONObject("data");
        if (data == null) {
            throw new ServiceException("百炼上传凭证返回为空");
        }
        return data;
    }

    private static void postMultipart(String host, String accessKeyId, String signature, String policy,
                                      String acl, String forbid, String key, File file, String fileName)
            throws Exception {
        String boundary = "----DashScopeForm" + System.currentTimeMillis();
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        writeTextPart(bos, boundary, "OSSAccessKeyId", accessKeyId);
        writeTextPart(bos, boundary, "Signature", signature);
        writeTextPart(bos, boundary, "policy", policy);
        if (StringUtils.isNotEmpty(acl)) {
            writeTextPart(bos, boundary, "x-oss-object-acl", acl);
        }
        if (StringUtils.isNotEmpty(forbid)) {
            writeTextPart(bos, boundary, "x-oss-forbid-overwrite", forbid);
        }
        writeTextPart(bos, boundary, "key", key);
        writeTextPart(bos, boundary, "success_action_status", "200");
        writeFilePart(bos, boundary, "file", fileName, file);
        byte[] end = ("--" + boundary + "--\r\n").getBytes(StandardCharsets.UTF_8);
        bos.write(end);
        byte[] body = bos.toByteArray();

        HttpURLConnection conn = (HttpURLConnection) new URL(host).openConnection();
        conn.setConnectTimeout(20000);
        conn.setReadTimeout(120000);
        conn.setRequestMethod("POST");
        conn.setDoOutput(true);
        conn.setRequestProperty("Content-Type", "multipart/form-data; boundary=" + boundary);
        conn.setRequestProperty("Connection", "close");
        conn.setFixedLengthStreamingMode(body.length);
        OutputStream os = conn.getOutputStream();
        int off = 0;
        final int chunk = 32 * 1024;
        while (off < body.length) {
            int n = Math.min(chunk, body.length - off);
            os.write(body, off, n);
            off += n;
        }
        os.flush();
        os.close();
        int code = conn.getResponseCode();
        String resp = readAll(code >= 400 ? conn.getErrorStream() : conn.getInputStream());
        conn.disconnect();
        if (code < 200 || code >= 300) {
            throw new ServiceException("上传临时文件失败 HTTP " + code + "：" + truncate(resp, 240));
        }
    }

    private static void writeTextPart(ByteArrayOutputStream bos, String boundary, String name, String value)
            throws Exception {
        String part = "--" + boundary + "\r\n"
                + "Content-Disposition: form-data; name=\"" + name + "\"\r\n\r\n"
                + (value == null ? "" : value) + "\r\n";
        bos.write(part.getBytes(StandardCharsets.UTF_8));
    }

    private static void writeFilePart(ByteArrayOutputStream bos, String boundary, String name,
                                      String fileName, File file) throws Exception {
        String head = "--" + boundary + "\r\n"
                + "Content-Disposition: form-data; name=\"" + name + "\"; filename=\"" + fileName + "\"\r\n"
                + "Content-Type: application/octet-stream\r\n\r\n";
        bos.write(head.getBytes(StandardCharsets.UTF_8));
        FileInputStream in = new FileInputStream(file);
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) >= 0) {
            bos.write(buf, 0, n);
        }
        in.close();
        bos.write("\r\n".getBytes(StandardCharsets.UTF_8));
    }

    private static String readAll(InputStream in) throws Exception {
        if (in == null) {
            return "";
        }
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[4096];
        int n;
        while ((n = in.read(buf)) >= 0) {
            bos.write(buf, 0, n);
        }
        in.close();
        return new String(bos.toByteArray(), StandardCharsets.UTF_8);
    }

    private static String sanitizeFileName(String name) {
        if (name == null || name.trim().isEmpty()) {
            return "image.jpg";
        }
        String n = name.replaceAll("[\\\\/:*?\"<>|\\s]+", "_");
        if (!n.toLowerCase().matches(".*\\.(jpe?g|png|webp|bmp)$")) {
            n = n + ".jpg";
        }
        if (n.length() > 80) {
            int dot = n.lastIndexOf('.');
            String ext = dot > 0 ? n.substring(dot) : ".jpg";
            n = n.substring(0, Math.min(60, n.length())) + ext;
        }
        return n;
    }

    private static String trimSlash(String base) {
        if (base == null || base.isEmpty()) {
            return "https://dashscope.aliyuncs.com/api/v1";
        }
        String b = base.trim();
        while (b.endsWith("/")) {
            b = b.substring(0, b.length() - 1);
        }
        return b;
    }

    private static String truncate(String s, int max) {
        if (s == null) {
            return "";
        }
        return s.length() <= max ? s : s.substring(0, max);
    }
}
