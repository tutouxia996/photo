package com.sq.bus.domain.vo;

import lombok.Data;

/**
 * 日记简笔画请求（可选覆盖默认提示词与尺寸）。
 */
@Data
public class JournalSketchRequest {

    /** local | siliconflow；空则用配置默认 */
    private String provider;

    /** 正向提示词；空则用配置默认 */
    private String prompt;

    /** 反向提示词；空则用配置默认 */
    private String negativePrompt;

    /** 输出尺寸，如 1024*1024；空则用配置默认 */
    private String size;
}
