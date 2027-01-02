package com.sq.bus.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;
import com.fasterxml.jackson.annotation.JsonFormat;
import lombok.Data;

import java.io.Serializable;
import java.util.Date;

/**
 * 私有邮票 biz_stamp
 */
@Data
@TableName("biz_stamp")
public class BizStamp implements Serializable {
    private static final long serialVersionUID = 1L;

    @TableId(value = "stamp_id", type = IdType.AUTO)
    private Long stampId;

    private String title;

    /** 裁剪后主图 */
    private String imageUrl;

    private String originalUrl;

    private String thumbUrl;

    private Integer width;

    private Integer height;

    private Integer issueYear;

    private String catalogNo;

    private String remark;

    /** 反光清漆/箔面：0关 1开 */
    private String fxGloss;

    /** 轻微凹凸：0关 1开 */
    private String fxEmboss;

    /** 针打微孔：0关 1开 */
    private String fxPin;

    /** 针打微孔参数 JSON：angle/density/phase */
    private String fxPinCfg;

    /** 所属套票（可空） */
    private Long setId;

    /** 套内顺序 */
    private Integer sortInSet;

    private String createBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date createTime;

    private String updateBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    /** 0 正常 2 删除 */
    private String delFlag;

    /** 套名（列表回填） */
    @TableField(exist = false)
    private String setTitle;

    /** 编辑时移出套票（exist=false） */
    @TableField(exist = false)
    private Boolean clearSet;
}
