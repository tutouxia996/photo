package com.sq.bus.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;
import com.fasterxml.jackson.annotation.JsonFormat;
import lombok.Data;

import java.io.Serializable;
import java.util.Date;

/**
 * 仿真书架图书 biz_sim_book
 */
@Data
@TableName("biz_sim_book")
public class BizSimBook implements Serializable {
    private static final long serialVersionUID = 1L;

    @TableId(value = "book_id", type = IdType.AUTO)
    private Long bookId;

    private String title;

    private String shortTitle;

    private String extension;

    private String fileName;

    private Long fileSize;

    private String filePath;

    private String fileUrl;

    private String coverUrl;

    private String spineUrl;

    /** 书脊色板 JSON 数组字符串 */
    private String spineColors;

    private Integer spineWidth;

    private Integer spineHeight;

    private Boolean textLight;

    private Integer spineVersion;

    private String stance;

    /** 搁板层，从 0 起 */
    private Integer shelfRow;

    /** 同层水平位置（像素，相对搁板左侧） */
    private Integer shelfX;

    private Integer sortIndex;

    /** 阅读引擎：pdf / txt / foliate / image */
    private String progressEngine;

    /** 阅读页码或位置序号 */
    private Integer progressPage;

    /** EPUB 等 CFI 定位 */
    private String progressCfi;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date progressUpdatedAt;

    private String createBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date createTime;

    private String updateBy;

    @JsonFormat(pattern = "yyyy-MM-dd HH:mm:ss")
    private Date updateTime;

    private String remark;
}
