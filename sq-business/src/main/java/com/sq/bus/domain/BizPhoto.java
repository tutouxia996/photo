package com.sq.bus.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;
import com.fasterxml.jackson.annotation.JsonFormat;
import lombok.Data;

import java.io.Serializable;
import java.math.BigDecimal;
import java.util.Date;

/**
 * 图片 biz_photo
 */
@Data
@TableName("biz_photo")
public class BizPhoto implements Serializable {
    private static final long serialVersionUID = 1L;

    @TableId(value = "photo_id", type = IdType.AUTO)
    private Long photoId;

    private Long albumId;

    private String fileName;

    private String filePath;

    private String fileUrl;

    private String thumbUrl;

    private Long fileSize;

    /** 文件类型：1图片 2视频 3本地3D高斯(PLY) */
    private Integer fileType;

    /** 是否360全景：1是 0否 空未检测 */
    @TableField("is_pano")
    private Integer isPano;

    /** 视频时长（秒） */
    private Integer duration;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date shootTime;

    private BigDecimal latitude;

    private BigDecimal longitude;

    /**
     * 坐标来源：exif / video / gpx_match / manual / time_interp / ai_landmark / region_center
     */
    private String locationSource;

    /** 坐标置信度 0~1（兜底估计用） */
    private BigDecimal locationConfidence;

    private String address;

    private String province;

    private String city;

    private String district;

    private String cameraModel;

    private String lensInfo;

    private String aperture;

    private String shutterSpeed;

    private Integer iso;

    private String focalLength;

    private String md5;

    private Integer sortOrder;

    private String createBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date createTime;

    private String updateBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    private String remark;

    /** IMU 侧车目录（通常与视频同目录） */
    private String imuDir;

    /** 是否已关联可用 IMU：0否 1是 */
    private Integer imuReady;

    /** 已关联 IMU 文件名，逗号分隔 */
    private String imuFiles;

    /** 出图质量分 0-100，未打分为空 */
    private Integer aestheticScore;

    /** 是否达到图生图门槛：0否 1是，空未打分 */
    private Integer scorePass;

    /** 打分摘要，如 偏糊 / 过曝 / 合格 */
    private String scoreReason;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date scoredAt;

    /** 来源：original 原片，ai_draw AI 出图 */
    private String originType;

    /** AI 出图时的源照片 ID */
    private Long sourcePhotoId;

    /** 0未删除 1已删除 2回收站 */
    private Integer deleted;

    /** 当前登录用户是否可编辑/删除（非库字段，按所属相册权限填充） */
    @TableField(exist = false)
    private Boolean canEdit;
}
