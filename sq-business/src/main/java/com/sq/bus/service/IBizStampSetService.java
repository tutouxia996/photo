package com.sq.bus.service;

import com.baomidou.mybatisplus.extension.service.IService;
import com.sq.bus.domain.BizStampSet;

import java.util.Collection;
import java.util.List;
import java.util.Map;

public interface IBizStampSetService extends IService<BizStampSet> {

    List<BizStampSet> listMine(String username);

    BizStampSet getMine(Long setId, String username);

    BizStampSet createMine(BizStampSet body, String username);

    BizStampSet updateMine(BizStampSet body, String username);

    boolean removeMine(Long setId, String username);

    /** 批量归入套票；setId 为 null 表示移出套 */
    int assignStamps(Collection<Long> stampIds, Long setId, String username);

    /** setId -> title，仅当前用户未删除套 */
    Map<Long, String> titleMapMine(String username, Collection<Long> setIds);
}
