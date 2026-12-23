package com.sq.bus.service;

import org.springframework.web.multipart.MultipartFile;

import java.util.Map;

/**
 * 视频 IMU 侧车导入（OpenCamera Sensors 等）。
 */
public interface IBizPhotoImuService {

    /**
     * 批量导入 CSV，按文件名 stem 匹配相册内视频，复制到视频同目录并回写 biz_photo。
     *
     * @param albumId 相册
     * @param files   csv（可多选；也可传同一次录制的 gyro/accel/timestamps）
     * @param photoId 可选：强制挂到指定视频（忽略文件名匹配）
     * @param username 操作者
     */
    Map<String, Object> importImuFiles(Long albumId, MultipartFile[] files, Long photoId, String username);

    /**
     * 扫描视频同目录，按命名约定回填 imu 字段（不上传）。
     */
    Map<String, Object> discoverImuInAlbum(Long albumId, String username);
}
