-- 私有邮票图库
USE `photo`;

CREATE TABLE IF NOT EXISTS `biz_stamp` (
  `stamp_id`      bigint(20)    NOT NULL AUTO_INCREMENT COMMENT '邮票ID',
  `title`          varchar(200)  DEFAULT '' COMMENT '标题',
  `image_url`      varchar(500)  NOT NULL COMMENT '裁剪后图片路径（相对或可访问URL）',
  `original_url`   varchar(500)  DEFAULT NULL COMMENT '原始上传图',
  `thumb_url`      varchar(500)  DEFAULT NULL COMMENT '缩略图（可与 image 相同）',
  `width`          int(11)       DEFAULT NULL COMMENT '裁剪图宽',
  `height`         int(11)       DEFAULT NULL COMMENT '裁剪图高',
  `issue_year`     int(11)       DEFAULT NULL COMMENT '发行年（可选）',
  `catalog_no`     varchar(64)   DEFAULT NULL COMMENT '志号（可选）',
  `remark`         varchar(500)  DEFAULT NULL COMMENT '备注',
  `fx_gloss`       char(1)       DEFAULT '0' COMMENT '反光清漆/箔面（0关 1开）',
  `fx_emboss`      char(1)       DEFAULT '0' COMMENT '轻微凹凸浮雕（0关 1开）',
  `fx_pin`         char(1)       DEFAULT '0' COMMENT '针打微孔高光（0关 1开）',
  `fx_pin_cfg`     varchar(500)  DEFAULT NULL COMMENT '针打微孔参数JSON text/angle/density/phase',
  `set_id`         bigint(20)    DEFAULT NULL COMMENT '所属套票ID',
  `sort_in_set`    int(11)       DEFAULT NULL COMMENT '套内顺序',
  `create_by`      varchar(64)   DEFAULT '' COMMENT '所有者',
  `create_time`    datetime      DEFAULT NULL COMMENT '创建时间',
  `update_by`      varchar(64)   DEFAULT '' COMMENT '更新者',
  `update_time`    datetime      DEFAULT NULL COMMENT '更新时间',
  `del_flag`       char(1)       DEFAULT '0' COMMENT '删除标志（0存在 2删除）',
  PRIMARY KEY (`stamp_id`),
  KEY `idx_create_by` (`create_by`),
  KEY `idx_issue_year` (`issue_year`),
  KEY `idx_set_id` (`set_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='私有邮票扫描图库';

CREATE TABLE IF NOT EXISTS `biz_stamp_set` (
  `set_id`        bigint(20)    NOT NULL AUTO_INCREMENT COMMENT '套票ID',
  `title`         varchar(200)  NOT NULL COMMENT '套名',
  `catalog_no`    varchar(64)   DEFAULT NULL COMMENT '套志号（可选）',
  `issue_year`    int(11)       DEFAULT NULL COMMENT '发行年（可选）',
  `remark`        varchar(500)  DEFAULT NULL COMMENT '备注',
  `create_by`     varchar(64)   DEFAULT '' COMMENT '所有者',
  `create_time`   datetime      DEFAULT NULL COMMENT '创建时间',
  `update_by`     varchar(64)   DEFAULT '' COMMENT '更新者',
  `update_time`   datetime      DEFAULT NULL COMMENT '更新时间',
  `del_flag`      char(1)       DEFAULT '0' COMMENT '删除标志（0存在 2删除）',
  PRIMARY KEY (`set_id`),
  KEY `idx_create_by` (`create_by`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='私有邮票套票';
