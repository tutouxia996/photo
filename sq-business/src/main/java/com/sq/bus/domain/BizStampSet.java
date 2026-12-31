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
 * 私有邮票套票 biz_stamp_set
 */
@Data
@TableName("biz_stamp_set")
public class BizStampSet implements Serializable {
    private static final long serialVersionUID = 1L;

    @TableId(value = "set_id", type = IdType.AUTO)
    private Long setId;

    private String title;

    private String catalogNo;

    private Integer issueYear;

    private String remark;

    private String createBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date createTime;

    private String updateBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    /** 0 正常 2 删除 */
    private String delFlag;

    /** 套内枚数（列表回填） */
    @TableField(exist = false)
    private Integer stampCount;
}
