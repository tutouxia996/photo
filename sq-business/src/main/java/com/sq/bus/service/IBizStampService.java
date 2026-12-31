package com.sq.bus.service;

import com.baomidou.mybatisplus.extension.service.IService;
import com.sq.bus.domain.BizStamp;

import java.util.List;

public interface IBizStampService extends IService<BizStamp> {

    /**
     * @param keyword   标题/志号/备注
     * @param setId     筛选某套；与 ungrouped 互斥时优先 setId
     * @param ungrouped true 仅未分组
     * @param sort      id | set | year，默认 id
     */
    List<BizStamp> listMine(String username, String keyword, Long setId, Boolean ungrouped, String sort);

    BizStamp getMine(Long stampId, String username);

    BizStamp createMine(BizStamp stamp, String username);

    BizStamp updateMine(BizStamp stamp, String username);

    boolean removeMine(Long stampId, String username);
}
