package com.sq.bus.service;

import com.baomidou.mybatisplus.extension.service.IService;
import com.sq.bus.domain.BizStamp;

import java.util.List;

public interface IBizStampService extends IService<BizStamp> {

    List<BizStamp> listMine(String username, String keyword);

    BizStamp getMine(Long stampId, String username);

    BizStamp createMine(BizStamp stamp, String username);

    BizStamp updateMine(BizStamp stamp, String username);

    boolean removeMine(Long stampId, String username);
}
