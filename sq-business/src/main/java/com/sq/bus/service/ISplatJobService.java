package com.sq.bus.service;

import com.sq.bus.domain.BizPhoto;
import com.sq.bus.domain.vo.SplatJobStatusVo;
import org.springframework.web.multipart.MultipartFile;

import java.io.File;

public interface ISplatJobService {

    SplatJobStatusVo status(Long photoId);

    /**
     * @param quality           fast / balanced / fine，空则 balanced
     * @param inputType         auto / perspective / pano，空则 auto
     * @param extraPhotoIds     同相册附加视频（补拍/多段），可空
     * @param reconstructMode   traditional（默认，COLMAP+Brush）/ street（VGGT 长街景）
     */
    SplatJobStatusVo start(Long photoId, String operator, String quality, String inputType,
                           java.util.List<Long> extraPhotoIds, String reconstructMode);

    /** 取消排队/尝试结束本机进程（尽力而为） */
    SplatJobStatusVo cancel(Long photoId);

    /** 删除本机产物与任务记录 */
    boolean deleteResult(Long photoId);

    /**
     * 导入外部 PLY（如 OOOSplat final.ply）到相册，记为 fileType=3。
     * @param sourcePhotoId 可选，关联源视频/照片；为空则独立 3D 条目
     */
    BizPhoto importPly(Long albumId, MultipartFile file, Long sourcePhotoId, String operator) throws Exception;

    File resolvePlyFile(Long photoId);

    File resolveCoverFile(Long photoId);
}
