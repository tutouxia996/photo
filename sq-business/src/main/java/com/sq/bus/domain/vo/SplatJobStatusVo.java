package com.sq.bus.domain.vo;

import com.fasterxml.jackson.annotation.JsonFormat;
import lombok.Data;

import java.util.ArrayList;
import java.util.Date;
import java.util.List;

@Data
public class SplatJobStatusVo {
    private Long photoId;
    /** 写入相册后的 3D 条目 photoId（fileType=3） */
    private Long resultPhotoId;
    private Long jobId;
    private String status;
    private String step;
    private String message;
    private Integer frameCount;
    /** COLMAP 成功注册的图像数 */
    private Integer registeredImages;
    /** 参与重建的视频段数 */
    private Integer videoCount;
    /** fast / balanced / fine */
    private String quality;
    /** traditional（COLMAP+Brush）/ street（VGGT 长街景） */
    private String reconstructMode;
    /** 本机是否允许选长街景（显存/显卡检测） */
    private Boolean streetAvailable;
    /** 不可用时的原因（前端展示） */
    private String streetUnavailableReason;
    /** 检测到的 GPU 名称 */
    private String gpuName;
    /** 检测到的显存 MB */
    private Integer gpuVramMb;
    /** 是否已用 GPS 基线把模型缩放到米制 */
    private Boolean metricScaled;
    /** 应用的尺度因子（COLMAP→米）；未定尺时为 null */
    private Double metricScale;
    /** 0–100 整体进度（管线阶段估算） */
    private Integer progress;
    /** 任务日志尾部（多行文本，兼容旧前端） */
    private String logTail;
    /** 结构化日志（最近若干条） */
    private List<SplatLogLineVo> logs = new ArrayList<SplatLogLineVo>();
    /** 日志总条数（文件内） */
    private Integer logTotal;
    /** 当前返回的日志条数 */
    private Integer logShown;
    /** 当前阶段 id：analyze/frames/features/match/sfm/train/publish */
    private String phaseId;
    /** 当前阶段中文名 */
    private String phaseLabel;
    /** 七阶段进度条 */
    private List<SplatPhaseVo> phases = new ArrayList<SplatPhaseVo>();
    /** 耗时毫秒 */
    private Long elapsedMs;
    /** 高斯点数量（PLY vertex） */
    private Long splatCount;
    /** PLY 字节数 */
    private Long plySizeBytes;
    /** COLMAP 三维点数 */
    private Integer points3d;
    private boolean plyReady;
    private boolean enabled;
    private String hint;
    /** 源视频是否已关联 IMU 侧车 */
    private Boolean imuReady;
    /** 已关联 IMU 文件名摘要 */
    private String imuFiles;
    /** IMU 目录 */
    private String imuDir;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date startTime;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date finishTime;

    @Data
    public static class SplatPhaseVo {
        private String id;
        private String label;
        /** pending | active | done | failed */
        private String state;
    }

    @Data
    public static class SplatLogLineVo {
        private String time;
        private String tag;
        private String message;
    }
}
