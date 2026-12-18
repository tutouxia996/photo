package com.sq.admin.stamps.controller;

import com.sq.bus.domain.BizStamp;
import com.sq.bus.service.IBizStampService;
import com.sq.common.core.controller.BaseController;
import com.sq.common.core.domain.AjaxResult;
import com.sq.common.utils.SecurityUtils;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/**
 * 私有邮票图库（本人扫描/拍摄）
 */
@RestController
@RequestMapping("/stamps/mine")
public class StampMineController extends BaseController {

    @Autowired
    private IBizStampService stampService;

    private String requireUser() {
        String username = SecurityUtils.getUsername();
        if (StringUtils.isEmpty(username)) {
            throw new com.sq.common.exception.ServiceException("未登录");
        }
        return username;
    }

    @GetMapping("/list")
    public AjaxResult list(@RequestParam(value = "q", required = false) String q) {
        return success(stampService.listMine(requireUser(), q));
    }

    @GetMapping("/{stampId}")
    public AjaxResult get(@PathVariable Long stampId) {
        return success(stampService.getMine(stampId, requireUser()));
    }

    @PostMapping
    public AjaxResult add(@RequestBody BizStamp body) {
        return success(stampService.createMine(body, requireUser()));
    }

    @PutMapping
    public AjaxResult edit(@RequestBody BizStamp body) {
        return success(stampService.updateMine(body, requireUser()));
    }

    @DeleteMapping("/{stampId}")
    public AjaxResult remove(@PathVariable Long stampId) {
        return toAjax(stampService.removeMine(stampId, requireUser()) ? 1 : 0);
    }
}
