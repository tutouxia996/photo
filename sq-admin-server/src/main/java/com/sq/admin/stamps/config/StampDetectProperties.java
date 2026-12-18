package com.sq.admin.stamps.config;

import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

/**
 * 邮票检测推理服务配置
 */
@Component
@ConfigurationProperties(prefix = "stamp.detect")
public class StampDetectProperties {

    /** 推理服务完整 URL，例如 http://127.0.0.1:8091/detect */
    private String url = "http://127.0.0.1:8091/detect";

    /** 连接超时 ms */
    private int connectTimeoutMs = 3000;

    /** 读取超时 ms（含模型推理） */
    private int readTimeoutMs = 60000;

    /** 是否启用转发；关闭时接口直接返回不可用，前端走本地启发式 */
    private boolean enabled = true;

    public String getUrl() {
        return url;
    }

    public void setUrl(String url) {
        this.url = url;
    }

    public int getConnectTimeoutMs() {
        return connectTimeoutMs;
    }

    public void setConnectTimeoutMs(int connectTimeoutMs) {
        this.connectTimeoutMs = connectTimeoutMs;
    }

    public int getReadTimeoutMs() {
        return readTimeoutMs;
    }

    public void setReadTimeoutMs(int readTimeoutMs) {
        this.readTimeoutMs = readTimeoutMs;
    }

    public boolean isEnabled() {
        return enabled;
    }

    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }
}
