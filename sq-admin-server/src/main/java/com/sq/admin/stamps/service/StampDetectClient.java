package com.sq.admin.stamps.service;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.sq.admin.stamps.config.StampDetectProperties;
import com.sq.common.exception.ServiceException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/**
 * 转发原图到 stamp-detect 推理服务
 */
@Service
public class StampDetectClient {

    private static final Logger log = LoggerFactory.getLogger(StampDetectClient.class);

    @Autowired
    private StampDetectProperties props;

    public JSONObject detect(MultipartFile file) {
        if (!props.isEnabled()) {
            throw new ServiceException("邮票检测服务未启用");
        }
        if (file == null || file.isEmpty()) {
            throw new ServiceException("请上传图片");
        }
        String boundary = "----StampDetect" + UUID.randomUUID().toString().replace("-", "");
        HttpURLConnection conn = null;
        try {
            URL url = new URL(props.getUrl());
            conn = (HttpURLConnection) url.openConnection();
            conn.setConnectTimeout(props.getConnectTimeoutMs());
            conn.setReadTimeout(props.getReadTimeoutMs());
            conn.setDoOutput(true);
            conn.setRequestMethod("POST");
            conn.setRequestProperty("Content-Type", "multipart/form-data; boundary=" + boundary);
            conn.setRequestProperty("Accept", "application/json");

            String filename = file.getOriginalFilename();
            if (filename == null || filename.isEmpty()) {
                filename = "stamp.jpg";
            }
            String contentType = file.getContentType();
            if (contentType == null || contentType.isEmpty()) {
                contentType = "application/octet-stream";
            }

            try (OutputStream out = conn.getOutputStream()) {
                String head = "--" + boundary + "\r\n"
                        + "Content-Disposition: form-data; name=\"file\"; filename=\""
                        + filename.replace("\"", "") + "\"\r\n"
                        + "Content-Type: " + contentType + "\r\n\r\n";
                out.write(head.getBytes(StandardCharsets.UTF_8));
                try (InputStream in = file.getInputStream()) {
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) >= 0) {
                        out.write(buf, 0, n);
                    }
                }
                out.write("\r\n".getBytes(StandardCharsets.UTF_8));
                out.write(("--" + boundary + "--\r\n").getBytes(StandardCharsets.UTF_8));
                out.flush();
            }

            int code = conn.getResponseCode();
            InputStream bodyStream = code >= 400 ? conn.getErrorStream() : conn.getInputStream();
            String body = readFully(bodyStream);
            if (code >= 400) {
                log.warn("stamp-detect HTTP {}: {}", code, body);
                throw new ServiceException("检测服务错误 HTTP " + code);
            }
            JSONObject json = JSON.parseObject(body);
            if (json == null) {
                throw new ServiceException("检测服务返回空响应");
            }
            return json;
        } catch (ServiceException e) {
            throw e;
        } catch (Exception e) {
            log.warn("stamp-detect unreachable: {}", e.getMessage());
            throw new ServiceException("检测服务不可用，请稍后重试或改用本地识别");
        } finally {
            if (conn != null) {
                conn.disconnect();
            }
        }
    }

    private static String readFully(InputStream in) throws Exception {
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
        return bos.toString(StandardCharsets.UTF_8.name());
    }
}
