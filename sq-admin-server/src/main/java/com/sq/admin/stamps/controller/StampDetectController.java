package com.sq.admin.stamps.controller;

import com.alibaba.fastjson2.JSONObject;
import com.sq.admin.stamps.service.StampDetectClient;
import com.sq.common.core.controller.BaseController;
import com.sq.common.core.domain.AjaxResult;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.SecurityUtils;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

/**
 * 私有邮票：后端模型检测（转发 stamp-detect）
 */
@RestController
@RequestMapping("/stamps/mine")
public class StampDetectController extends BaseController {

    @Autowired
    private StampDetectClient stampDetectClient;

    private void requireUser() {
        String username = SecurityUtils.getUsername();
        if (StringUtils.isEmpty(username)) {
            throw new ServiceException("未登录");
        }
    }

    /**
     * 检测票面区域。服务不可用时返回 code=503 风格错误，前端回退本地启发式。
     */
    @PostMapping("/detect")
    public AjaxResult detect(@RequestParam("file") MultipartFile file) {
        requireUser();
        try {
            JSONObject data = stampDetectClient.detect(file);
            return success(data);
        } catch (ServiceException e) {
            AjaxResult err = AjaxResult.error(e.getMessage());
            err.put("code", 503);
            err.put("fallback", true);
            return err;
        }
    }
}
