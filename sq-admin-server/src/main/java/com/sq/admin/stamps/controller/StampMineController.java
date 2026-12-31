package com.sq.admin.stamps.controller;

import com.sq.bus.domain.BizStamp;
import com.sq.bus.domain.BizStampSet;
import com.sq.bus.service.IBizStampService;
import com.sq.bus.service.IBizStampSetService;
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

import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Map;

/**
 * 私有邮票图库（本人扫描/拍摄）
 */
@RestController
@RequestMapping("/stamps/mine")
public class StampMineController extends BaseController {

    @Autowired
    private IBizStampService stampService;

    @Autowired
    private IBizStampSetService stampSetService;

    private String requireUser() {
        String username = SecurityUtils.getUsername();
        if (StringUtils.isEmpty(username)) {
            throw new com.sq.common.exception.ServiceException("未登录");
        }
        return username;
    }

    @GetMapping("/list")
    public AjaxResult list(
            @RequestParam(value = "q", required = false) String q,
            @RequestParam(value = "setId", required = false) Long setId,
            @RequestParam(value = "ungrouped", required = false) Boolean ungrouped,
            @RequestParam(value = "sort", required = false) String sort) {
        return success(stampService.listMine(requireUser(), q, setId, ungrouped, sort));
    }

    @GetMapping("/sets")
    public AjaxResult listSets() {
        return success(stampSetService.listMine(requireUser()));
    }

    @PostMapping("/sets")
    public AjaxResult addSet(@RequestBody BizStampSet body) {
        return success(stampSetService.createMine(body, requireUser()));
    }

    @PutMapping("/sets")
    public AjaxResult editSet(@RequestBody BizStampSet body) {
        return success(stampSetService.updateMine(body, requireUser()));
    }

    @DeleteMapping("/sets/{setId}")
    public AjaxResult removeSet(@PathVariable Long setId) {
        return toAjax(stampSetService.removeMine(setId, requireUser()) ? 1 : 0);
    }

    @PutMapping("/assign-set")
    public AjaxResult assignSet(@RequestBody Map<String, Object> body) {
        List<Long> stampIds = new ArrayList<>();
        Object idsObj = body == null ? null : body.get("stampIds");
        if (idsObj instanceof Collection) {
            for (Object v : (Collection<?>) idsObj) {
                if (v == null) {
                    continue;
                }
                stampIds.add(Long.valueOf(String.valueOf(v)));
            }
        }
        Long setId = null;
        if (body != null && body.get("setId") != null && StringUtils.isNotEmpty(String.valueOf(body.get("setId")))) {
            setId = Long.valueOf(String.valueOf(body.get("setId")));
        }
        return success(stampSetService.assignStamps(stampIds, setId, requireUser()));
    }

    @GetMapping("/{stampId:\\d+}")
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

    @DeleteMapping("/{stampId:\\d+}")
    public AjaxResult remove(@PathVariable Long stampId) {
        return toAjax(stampService.removeMine(stampId, requireUser()) ? 1 : 0);
    }
}
