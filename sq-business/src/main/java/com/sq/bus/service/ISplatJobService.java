package com.sq.bus.service;

import com.sq.bus.domain.vo.SplatJobStatusVo;

import java.io.File;

public interface ISplatJobService {

    SplatJobStatusVo status(Long photoId);

    SplatJobStatusVo start(Long photoId, String operator);

    /** 取消排队/尝试结束本机进程（尽力而为） */
    SplatJobStatusVo cancel(Long photoId);

    /** 删除本机产物与任务记录 */
    boolean deleteResult(Long photoId);

    File resolvePlyFile(Long photoId);

    File resolveCoverFile(Long photoId);
}
