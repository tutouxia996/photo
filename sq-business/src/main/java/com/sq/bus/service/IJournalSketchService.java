package com.sq.bus.service;

import com.sq.bus.domain.vo.JournalSketchRequest;

import java.util.Map;

/**
 * 日记本简笔画贴纸：万相图生图 + 本地抠白底。
 */
public interface IJournalSketchService {

    /** 默认提示词 / 尺寸等，供前端表单回填 */
    Map<String, Object> defaults();

    /**
     * 将相册照片转为透明简笔画贴纸。
     *
     * @param request 可选覆盖 prompt / size；null 则全用配置默认
     * @return src/thumbSrc/width/height/aspect/kind 等，供日记贴图直接使用
     */
    Map<String, Object> sketchPhoto(Long photoId, JournalSketchRequest request, String operator);
}
