package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import com.baomidou.mybatisplus.extension.service.impl.ServiceImpl;
import com.sq.bus.domain.BizStamp;
import com.sq.bus.mapper.BizStampMapper;
import com.sq.bus.service.IBizStampService;
import com.sq.bus.service.IBizStampSetService;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.annotation.Lazy;
import org.springframework.stereotype.Service;

import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.stream.Collectors;

@Service
public class BizStampServiceImpl extends ServiceImpl<BizStampMapper, BizStamp> implements IBizStampService {

    @Lazy
    @Autowired
    private IBizStampSetService stampSetService;

    @Override
    public List<BizStamp> listMine(String username, String keyword, Long setId, Boolean ungrouped, String sort) {
        LambdaQueryWrapper<BizStamp> q = new LambdaQueryWrapper<BizStamp>()
                .eq(BizStamp::getCreateBy, username)
                .eq(BizStamp::getDelFlag, "0");
        if (setId != null) {
            q.eq(BizStamp::getSetId, setId);
        } else if (Boolean.TRUE.equals(ungrouped)) {
            q.isNull(BizStamp::getSetId);
        }
        if (StringUtils.isNotEmpty(keyword)) {
            q.and(w -> w.like(BizStamp::getTitle, keyword)
                    .or().like(BizStamp::getCatalogNo, keyword)
                    .or().like(BizStamp::getRemark, keyword));
        }
        String s = sort == null ? "id" : sort.trim().toLowerCase();
        if ("set".equals(s)) {
            // 有套的在前：set_id DESC 把 null 放到后面（MySQL 默认 ASC 时 null 先）；这里用 set_id IS NULL, set_id, sort_in_set, stamp_id
            q.last("ORDER BY (set_id IS NULL) ASC, set_id ASC, sort_in_set ASC, stamp_id ASC");
        } else if ("year".equals(s)) {
            q.last("ORDER BY (issue_year IS NULL) ASC, issue_year DESC, stamp_id DESC");
        } else {
            q.orderByDesc(BizStamp::getStampId);
        }
        List<BizStamp> rows = list(q);
        fillSetTitles(rows, username);
        return rows;
    }

    private void fillSetTitles(List<BizStamp> rows, String username) {
        if (rows == null || rows.isEmpty()) {
            return;
        }
        Set<Long> setIds = rows.stream()
                .map(BizStamp::getSetId)
                .filter(Objects::nonNull)
                .collect(Collectors.toSet());
        if (setIds.isEmpty()) {
            return;
        }
        Map<Long, String> titles = stampSetService.titleMapMine(username, setIds);
        for (BizStamp row : rows) {
            if (row.getSetId() != null) {
                row.setSetTitle(titles.get(row.getSetId()));
            }
        }
    }

    @Override
    public BizStamp getMine(Long stampId, String username) {
        BizStamp stamp = getById(stampId);
        if (stamp == null || !"0".equals(stamp.getDelFlag())) {
            throw new ServiceException("邮票不存在");
        }
        if (!username.equals(stamp.getCreateBy())) {
            throw new ServiceException("无权查看该邮票");
        }
        if (stamp.getSetId() != null) {
            Map<Long, String> titles = stampSetService.titleMapMine(username, Collections.singletonList(stamp.getSetId()));
            stamp.setSetTitle(titles.get(stamp.getSetId()));
        }
        return stamp;
    }

    @Override
    public BizStamp createMine(BizStamp stamp, String username) {
        if (stamp == null || StringUtils.isEmpty(stamp.getImageUrl())) {
            throw new ServiceException("请先上传邮票图片");
        }
        if (stamp.getSetId() != null) {
            stampSetService.getMine(stamp.getSetId(), username);
        }
        Date now = new Date();
        stamp.setStampId(null);
        stamp.setCreateBy(username);
        stamp.setUpdateBy(username);
        stamp.setCreateTime(now);
        stamp.setUpdateTime(now);
        stamp.setDelFlag("0");
        if (StringUtils.isEmpty(stamp.getTitle())) {
            stamp.setTitle("未命名邮票");
        }
        if (StringUtils.isEmpty(stamp.getThumbUrl())) {
            stamp.setThumbUrl(stamp.getImageUrl());
        }
        // 材质效果默认全关
        stamp.setFxGloss("1".equals(stamp.getFxGloss()) ? "1" : "0");
        stamp.setFxEmboss("1".equals(stamp.getFxEmboss()) ? "1" : "0");
        stamp.setFxPin("1".equals(stamp.getFxPin()) ? "1" : "0");
        if (!"1".equals(stamp.getFxPin())) {
            stamp.setFxPinCfg(null);
        }
        save(stamp);
        if (stamp.getSetId() != null) {
            Map<Long, String> titles = stampSetService.titleMapMine(username, Collections.singletonList(stamp.getSetId()));
            stamp.setSetTitle(titles.get(stamp.getSetId()));
        }
        return stamp;
    }

    @Override
    public BizStamp updateMine(BizStamp stamp, String username) {
        if (stamp == null || stamp.getStampId() == null) {
            throw new ServiceException("参数错误");
        }
        BizStamp existing = getMine(stamp.getStampId(), username);
        if (StringUtils.isNotEmpty(stamp.getTitle())) {
            existing.setTitle(stamp.getTitle());
        }
        if (stamp.getIssueYear() != null) {
            existing.setIssueYear(stamp.getIssueYear());
        }
        if (stamp.getCatalogNo() != null) {
            existing.setCatalogNo(stamp.getCatalogNo());
        }
        if (stamp.getRemark() != null) {
            existing.setRemark(stamp.getRemark());
        }
        if (stamp.getFxGloss() != null) {
            existing.setFxGloss("1".equals(stamp.getFxGloss()) ? "1" : "0");
        }
        if (stamp.getFxEmboss() != null) {
            existing.setFxEmboss("1".equals(stamp.getFxEmboss()) ? "1" : "0");
        }
        boolean clearPinCfg = false;
        if (stamp.getFxPin() != null) {
            existing.setFxPin("1".equals(stamp.getFxPin()) ? "1" : "0");
            if (!"1".equals(existing.getFxPin())) {
                clearPinCfg = true;
                existing.setFxPinCfg(null);
            }
        }
        if (stamp.getFxPinCfg() != null) {
            String cfg = stamp.getFxPinCfg().trim();
            if (cfg.isEmpty() || "null".equalsIgnoreCase(cfg)) {
                clearPinCfg = true;
                existing.setFxPinCfg(null);
            } else {
                existing.setFxPinCfg(cfg);
            }
        }
        if (StringUtils.isNotEmpty(stamp.getImageUrl())) {
            existing.setImageUrl(stamp.getImageUrl());
            if (StringUtils.isEmpty(stamp.getThumbUrl())) {
                existing.setThumbUrl(stamp.getImageUrl());
            }
        }
        if (StringUtils.isNotEmpty(stamp.getThumbUrl())) {
            existing.setThumbUrl(stamp.getThumbUrl());
        }
        if (stamp.getWidth() != null) {
            existing.setWidth(stamp.getWidth());
        }
        if (stamp.getHeight() != null) {
            existing.setHeight(stamp.getHeight());
        }
        boolean clearSet = Boolean.TRUE.equals(stamp.getClearSet());
        if (clearSet) {
            existing.setSetId(null);
            existing.setSortInSet(null);
        } else if (stamp.getSetId() != null) {
            stampSetService.getMine(stamp.getSetId(), username);
            existing.setSetId(stamp.getSetId());
            if (stamp.getSortInSet() != null) {
                existing.setSortInSet(stamp.getSortInSet());
            }
        } else if (stamp.getSortInSet() != null) {
            existing.setSortInSet(stamp.getSortInSet());
        }
        existing.setUpdateBy(username);
        existing.setUpdateTime(new Date());
        updateById(existing);
        // updateById 默认忽略 null，清空套/针打参数需显式 set
        if (clearSet || clearPinCfg) {
            LambdaUpdateWrapper<BizStamp> clearUw = new LambdaUpdateWrapper<BizStamp>()
                    .eq(BizStamp::getStampId, existing.getStampId());
            if (clearSet) {
                clearUw.set(BizStamp::getSetId, null).set(BizStamp::getSortInSet, null);
            }
            if (clearPinCfg) {
                clearUw.set(BizStamp::getFxPinCfg, null);
            }
            update(null, clearUw);
        }
        if (clearSet) {
            existing.setSetTitle(null);
        } else if (existing.getSetId() != null) {
            Map<Long, String> titles = stampSetService.titleMapMine(username, Collections.singletonList(existing.getSetId()));
            existing.setSetTitle(titles.get(existing.getSetId()));
        } else {
            existing.setSetTitle(null);
        }
        return existing;
    }

    @Override
    public boolean removeMine(Long stampId, String username) {
        BizStamp existing = getMine(stampId, username);
        existing.setDelFlag("2");
        existing.setUpdateBy(username);
        existing.setUpdateTime(new Date());
        return updateById(existing);
    }
}
