package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.service.impl.ServiceImpl;
import com.sq.bus.domain.BizStamp;
import com.sq.bus.mapper.BizStampMapper;
import com.sq.bus.service.IBizStampService;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.springframework.stereotype.Service;

import java.util.Date;
import java.util.List;

@Service
public class BizStampServiceImpl extends ServiceImpl<BizStampMapper, BizStamp> implements IBizStampService {

    @Override
    public List<BizStamp> listMine(String username, String keyword) {
        LambdaQueryWrapper<BizStamp> q = new LambdaQueryWrapper<BizStamp>()
                .eq(BizStamp::getCreateBy, username)
                .eq(BizStamp::getDelFlag, "0")
                .orderByDesc(BizStamp::getStampId);
        if (StringUtils.isNotEmpty(keyword)) {
            q.and(w -> w.like(BizStamp::getTitle, keyword)
                    .or().like(BizStamp::getCatalogNo, keyword)
                    .or().like(BizStamp::getRemark, keyword));
        }
        return list(q);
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
        return stamp;
    }

    @Override
    public BizStamp createMine(BizStamp stamp, String username) {
        if (stamp == null || StringUtils.isEmpty(stamp.getImageUrl())) {
            throw new ServiceException("请先上传邮票图片");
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
        save(stamp);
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
        existing.setUpdateBy(username);
        existing.setUpdateTime(new Date());
        updateById(existing);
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
