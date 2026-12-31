package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import com.baomidou.mybatisplus.extension.service.impl.ServiceImpl;
import com.sq.bus.domain.BizStamp;
import com.sq.bus.domain.BizStampSet;
import com.sq.bus.mapper.BizStampMapper;
import com.sq.bus.mapper.BizStampSetMapper;
import com.sq.bus.service.IBizStampSetService;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.Collection;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.stream.Collectors;

@Service
public class BizStampSetServiceImpl extends ServiceImpl<BizStampSetMapper, BizStampSet> implements IBizStampSetService {

    @Autowired
    private BizStampMapper stampMapper;

    @Override
    public List<BizStampSet> listMine(String username) {
        List<BizStampSet> sets = list(new LambdaQueryWrapper<BizStampSet>()
                .eq(BizStampSet::getCreateBy, username)
                .eq(BizStampSet::getDelFlag, "0")
                .orderByDesc(BizStampSet::getSetId));
        if (sets.isEmpty()) {
            return sets;
        }
        List<BizStamp> stamps = stampMapper.selectList(new LambdaQueryWrapper<BizStamp>()
                .eq(BizStamp::getCreateBy, username)
                .eq(BizStamp::getDelFlag, "0")
                .isNotNull(BizStamp::getSetId)
                .select(BizStamp::getSetId));
        Map<Long, Long> counts = stamps.stream()
                .map(BizStamp::getSetId)
                .filter(Objects::nonNull)
                .collect(Collectors.groupingBy(id -> id, Collectors.counting()));
        for (BizStampSet s : sets) {
            Long c = counts.get(s.getSetId());
            s.setStampCount(c == null ? 0 : c.intValue());
        }
        return sets;
    }

    @Override
    public BizStampSet getMine(Long setId, String username) {
        BizStampSet set = getById(setId);
        if (set == null || !"0".equals(set.getDelFlag())) {
            throw new ServiceException("套票不存在");
        }
        if (!username.equals(set.getCreateBy())) {
            throw new ServiceException("无权操作该套票");
        }
        return set;
    }

    @Override
    public BizStampSet createMine(BizStampSet body, String username) {
        if (body == null || StringUtils.isEmpty(body.getTitle())) {
            throw new ServiceException("请填写套票名称");
        }
        Date now = new Date();
        BizStampSet row = new BizStampSet();
        row.setSetId(null);
        row.setTitle(body.getTitle().trim());
        row.setCatalogNo(body.getCatalogNo());
        row.setIssueYear(body.getIssueYear());
        row.setRemark(body.getRemark());
        row.setCreateBy(username);
        row.setUpdateBy(username);
        row.setCreateTime(now);
        row.setUpdateTime(now);
        row.setDelFlag("0");
        save(row);
        row.setStampCount(0);
        return row;
    }

    @Override
    public BizStampSet updateMine(BizStampSet body, String username) {
        if (body == null || body.getSetId() == null) {
            throw new ServiceException("参数错误");
        }
        BizStampSet existing = getMine(body.getSetId(), username);
        if (StringUtils.isNotEmpty(body.getTitle())) {
            existing.setTitle(body.getTitle().trim());
        }
        if (body.getCatalogNo() != null) {
            existing.setCatalogNo(body.getCatalogNo());
        }
        if (body.getIssueYear() != null) {
            existing.setIssueYear(body.getIssueYear());
        }
        if (body.getRemark() != null) {
            existing.setRemark(body.getRemark());
        }
        existing.setUpdateBy(username);
        existing.setUpdateTime(new Date());
        updateById(existing);
        return existing;
    }

    @Override
    @Transactional(rollbackFor = Exception.class)
    public boolean removeMine(Long setId, String username) {
        BizStampSet existing = getMine(setId, username);
        existing.setDelFlag("2");
        existing.setUpdateBy(username);
        existing.setUpdateTime(new Date());
        updateById(existing);
        stampMapper.update(null, new LambdaUpdateWrapper<BizStamp>()
                .eq(BizStamp::getCreateBy, username)
                .eq(BizStamp::getSetId, setId)
                .eq(BizStamp::getDelFlag, "0")
                .set(BizStamp::getSetId, null)
                .set(BizStamp::getSortInSet, null)
                .set(BizStamp::getUpdateBy, username)
                .set(BizStamp::getUpdateTime, new Date()));
        return true;
    }

    @Override
    @Transactional(rollbackFor = Exception.class)
    public int assignStamps(Collection<Long> stampIds, Long setId, String username) {
        if (stampIds == null || stampIds.isEmpty()) {
            throw new ServiceException("请选择邮票");
        }
        List<Long> ids = stampIds.stream().filter(Objects::nonNull).distinct().collect(Collectors.toList());
        if (ids.isEmpty()) {
            throw new ServiceException("请选择邮票");
        }
        if (setId != null) {
            getMine(setId, username);
        }
        List<BizStamp> owned = stampMapper.selectList(new LambdaQueryWrapper<BizStamp>()
                .in(BizStamp::getStampId, ids)
                .eq(BizStamp::getCreateBy, username)
                .eq(BizStamp::getDelFlag, "0"));
        if (owned.size() != ids.size()) {
            throw new ServiceException("部分邮票不存在或无权操作");
        }
        int sortBase = 0;
        if (setId != null) {
            // 只取套内最大顺序；sort_in_set 可能为 null，避免 stream unbox NPE
            List<BizStamp> inSet = stampMapper.selectList(new LambdaQueryWrapper<BizStamp>()
                    .eq(BizStamp::getCreateBy, username)
                    .eq(BizStamp::getDelFlag, "0")
                    .eq(BizStamp::getSetId, setId)
                    .select(BizStamp::getStampId, BizStamp::getSortInSet));
            if (inSet != null) {
                for (BizStamp s : inSet) {
                    if (s == null || s.getSortInSet() == null) {
                        continue;
                    }
                    if (s.getSortInSet() > sortBase) {
                        sortBase = s.getSortInSet();
                    }
                }
            }
        }
        int n = 0;
        Date now = new Date();
        for (Long stampId : ids) {
            LambdaUpdateWrapper<BizStamp> uw = new LambdaUpdateWrapper<BizStamp>()
                    .eq(BizStamp::getStampId, stampId)
                    .eq(BizStamp::getCreateBy, username)
                    .set(BizStamp::getSetId, setId)
                    .set(BizStamp::getUpdateBy, username)
                    .set(BizStamp::getUpdateTime, now);
            if (setId == null) {
                uw.set(BizStamp::getSortInSet, null);
            } else {
                sortBase++;
                uw.set(BizStamp::getSortInSet, sortBase);
            }
            n += stampMapper.update(null, uw);
        }
        return n;
    }

    @Override
    public Map<Long, String> titleMapMine(String username, Collection<Long> setIds) {
        if (setIds == null || setIds.isEmpty()) {
            return Collections.emptyMap();
        }
        Set<Long> ids = setIds.stream().filter(Objects::nonNull).collect(Collectors.toSet());
        if (ids.isEmpty()) {
            return Collections.emptyMap();
        }
        List<BizStampSet> rows = list(new LambdaQueryWrapper<BizStampSet>()
                .in(BizStampSet::getSetId, ids)
                .eq(BizStampSet::getCreateBy, username)
                .eq(BizStampSet::getDelFlag, "0")
                .select(BizStampSet::getSetId, BizStampSet::getTitle));
        Map<Long, String> map = new HashMap<>();
        for (BizStampSet row : rows) {
            map.put(row.getSetId(), row.getTitle());
        }
        return map;
    }
}
