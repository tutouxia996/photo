package com.sq.bus.domain.vo;

import com.fasterxml.jackson.annotation.JsonFormat;
import lombok.Data;

import java.util.Date;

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
    private boolean plyReady;
    private boolean enabled;
    private String hint;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date startTime;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date finishTime;
}
